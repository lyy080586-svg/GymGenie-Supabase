-- Migration: 00011_v5_2_state_machine_and_reconciliation.sql
-- Description: GymGenie Version 5.2 Strict Commit State Fencing, Auto-Escalation, and Audited Reconciliation
-- Strictly forward-only; does not modify historical migrations.

BEGIN;

-- ============================================================================
-- 1. Account Status Audit Log Table
-- Provides an immutable audit trail for all transition reservations, commits,
-- aborts, and operator reconciliations.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.account_status_audit_log (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  performed_by UUID NOT NULL REFERENCES public.profiles(id),
  previous_is_active BOOLEAN,
  new_is_active BOOLEAN,
  previous_state TEXT,
  new_state TEXT NOT NULL,
  operation_token UUID,
  status_version INT NOT NULL,
  notes TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.account_status_audit_log OWNER TO postgres;
ALTER TABLE public.account_status_audit_log ENABLE ROW LEVEL SECURITY;

-- Owner-only read access; all writes must occur via SECURITY DEFINER transition RPCs
DROP POLICY IF EXISTS "account_status_audit_log_owner_select" ON public.account_status_audit_log;
CREATE POLICY "account_status_audit_log_owner_select" ON public.account_status_audit_log
  AS RESTRICTIVE
  FOR SELECT
  TO authenticated
  USING (public.is_active_user() AND public.is_owner(auth.uid()));

REVOKE ALL ON TABLE public.account_status_audit_log FROM PUBLIC;
REVOKE ALL ON TABLE public.account_status_audit_log FROM anon;
GRANT SELECT ON TABLE public.account_status_audit_log TO authenticated;

-- ============================================================================
-- 2. Enhanced Phase 1 Reservation RPC: begin_account_status_transition
-- Strict Guards:
-- - Immediately blocks targets in 'reconciliation_required' regardless of timestamps.
-- - Automatically escalates expired 'pending' operations to 'reconciliation_required'
--   to permanently prevent overlapping GoTrue writes from delayed requests.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.begin_account_status_transition(
  p_profile_id UUID,
  p_requested_active BOOLEAN,
  p_lease_seconds INT DEFAULT 20
)
RETURNS TABLE (
  operation_token UUID,
  status_version INT,
  original_is_active BOOLEAN,
  lease_expires_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _target_role public.user_role;
  _current_is_active BOOLEAN;
  _current_version INT;
  _current_state TEXT;
  _current_token UUID;
  _current_expires TIMESTAMPTZ;
  _new_token UUID := gen_random_uuid();
  _new_version INT;
  _lease_expires TIMESTAMPTZ;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  -- Transaction-level advisory lock serializes transitions for this exact user
  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  -- Validate caller authorization
  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can modify account status' USING ERRCODE = '42501';
  END IF;

  -- Guard against owner self-deactivation
  IF p_profile_id = _caller AND p_requested_active = false THEN
    RAISE EXCEPTION 'Gym owner cannot deactivate their own account' USING ERRCODE = '42501';
  END IF;

  -- Validate target profile
  SELECT role, is_active, status_version, status_operation_state, status_operation_token, status_operation_expires_at
  INTO _target_role, _current_is_active, _current_version, _current_state, _current_token, _current_expires
  FROM public.profiles
  WHERE id = p_profile_id;

  IF _target_role IS NULL THEN
    RAISE EXCEPTION 'Target profile does not exist' USING ERRCODE = '22000';
  END IF;

  IF _target_role = 'owner' AND p_profile_id <> _caller THEN
    RAISE EXCEPTION 'Modifying the account status of another gym owner is not permitted' USING ERRCODE = '42501';
  END IF;

  -- 1. P0 GUARD: Explicitly block targets in reconciliation_required state
  IF _current_state = 'reconciliation_required' THEN
    RAISE EXCEPTION 'Profile is in reconciliation_required state and locked. An operator must reconcile this profile before any new transitions can begin.'
      USING ERRCODE = '55002';
  END IF;

  -- 2. P0 GUARD: Single-flight & In-Flight Transition Protection
  IF _current_state IN ('pending', 'auth_applied') THEN
    IF _current_expires > now() THEN
      RAISE EXCEPTION 'Concurrent account transition already in progress for this profile' USING ERRCODE = '55P03';
    ELSE
      -- Lease expired while still pending: The previous request crashed, timed out, or hung.
      -- Escalate to reconciliation_required to prevent overlapping Auth writes.
      UPDATE public.profiles
      SET
        status_operation_state = 'reconciliation_required',
        updated_at = now()
      WHERE id = p_profile_id;

      INSERT INTO public.account_status_audit_log (
        profile_id, performed_by, previous_is_active, new_is_active,
        previous_state, new_state, operation_token, status_version, notes
      ) VALUES (
        p_profile_id, _caller, _current_is_active, _current_is_active,
        _current_state, 'reconciliation_required', _current_token, _current_version,
        'Automatic escalation: previous transition lease expired while still in ' || _current_state || ' state'
      );

      RAISE EXCEPTION 'Previous operation expired without completing. Profile automatically escalated to reconciliation_required to prevent overlapping Auth writes.'
        USING ERRCODE = '55002';
    END IF;
  END IF;

  -- Calculate new monotonic version and lease window
  _new_version := coalesce(_current_version, 1) + 1;
  _lease_expires := now() + (least(greatest(p_lease_seconds, 5), 60) || ' seconds')::interval;

  -- Reserve the transition: DOES NOT touch profiles.is_active!
  UPDATE public.profiles
  SET
    status_version = _new_version,
    status_operation_token = _new_token,
    status_operation_state = 'pending',
    status_requested_active = p_requested_active,
    status_operation_expires_at = _lease_expires,
    updated_at = now()
  WHERE id = p_profile_id;

  INSERT INTO public.account_status_audit_log (
    profile_id, performed_by, previous_is_active, new_is_active,
    previous_state, new_state, operation_token, status_version, notes
  ) VALUES (
    p_profile_id, _caller, _current_is_active, _current_is_active,
    _current_state, 'pending', _new_token, _new_version,
    'Transition reserved: requested_active = ' || p_requested_active::text
  );

  RETURN QUERY SELECT _new_token, _new_version, _current_is_active, _lease_expires;
END;
$$;

ALTER FUNCTION public.begin_account_status_transition(UUID, BOOLEAN, INT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN, INT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN, INT) FROM anon;
GRANT EXECUTE ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN, INT) TO authenticated;

-- ============================================================================
-- 3. Strict Phase 2 Commit RPC: commit_account_status_transition
-- Strict Guards:
-- - Token must match.
-- - Expected version must match.
-- - State must be strictly 'pending' (or 'auth_applied').
-- - Lease must NOT have expired.
-- - Requested active state must be non-null.
-- - Aborted or failed operations CANNOT be committed by late requests.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.commit_account_status_transition(
  p_profile_id UUID,
  p_operation_token UUID,
  p_expected_version INT
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _current_token UUID;
  _current_version INT;
  _current_state TEXT;
  _current_expires TIMESTAMPTZ;
  _current_is_active BOOLEAN;
  _requested_active BOOLEAN;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can commit account status' USING ERRCODE = '42501';
  END IF;

  SELECT status_operation_token, status_version, status_operation_state, status_operation_expires_at, is_active, status_requested_active
  INTO _current_token, _current_version, _current_state, _current_expires, _current_is_active, _requested_active
  FROM public.profiles
  WHERE id = p_profile_id;

  -- 1. Operation token must match exactly
  IF _current_token IS NULL OR _current_token <> p_operation_token THEN
    RAISE EXCEPTION 'Stale transition commit rejected: operation token does not match' USING ERRCODE = '55000';
  END IF;

  -- 2. Status version must match exactly
  IF _current_version <> p_expected_version THEN
    RAISE EXCEPTION 'Stale transition commit rejected: expected version % does not match current version %', p_expected_version, _current_version
      USING ERRCODE = '55000';
  END IF;

  -- 3. State must be strictly 'pending' (or 'auth_applied')
  IF _current_state NOT IN ('pending', 'auth_applied') THEN
    RAISE EXCEPTION 'Commit rejected: operation state is %, expected pending', _current_state USING ERRCODE = '55000';
  END IF;

  -- 4. Lease must NOT have expired
  IF _current_expires IS NULL OR _current_expires <= now() THEN
    RAISE EXCEPTION 'Commit rejected: operation lease expired at %', _current_expires USING ERRCODE = '55001';
  END IF;

  -- 5. Requested state must be valid
  IF _requested_active IS NULL THEN
    RAISE EXCEPTION 'Commit rejected: requested active state is null' USING ERRCODE = '22000';
  END IF;

  -- Atomically apply requested status and mark completed
  UPDATE public.profiles
  SET
    is_active = _requested_active,
    status_operation_state = 'completed',
    status_operation_expires_at = NULL,
    updated_at = now()
  WHERE id = p_profile_id;

  INSERT INTO public.account_status_audit_log (
    profile_id, performed_by, previous_is_active, new_is_active,
    previous_state, new_state, operation_token, status_version, notes
  ) VALUES (
    p_profile_id, _caller, _current_is_active, _requested_active,
    _current_state, 'completed', p_operation_token, p_expected_version,
    'Commit finalized: is_active set to ' || _requested_active::text
  );
END;
$$;

ALTER FUNCTION public.commit_account_status_transition(UUID, UUID, INT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) FROM anon;
GRANT EXECUTE ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) TO authenticated;

-- ============================================================================
-- 4. Phase 2 Abort RPC: abort_account_status_transition
-- Permanently blocks subsequent commits by transitioning state to 'failed'
-- or 'reconciliation_required'.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.abort_account_status_transition(
  p_profile_id UUID,
  p_operation_token UUID,
  p_final_state TEXT DEFAULT 'failed',
  p_notes TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _current_token UUID;
  _current_version INT;
  _current_state TEXT;
  _current_is_active BOOLEAN;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can abort account status' USING ERRCODE = '42501';
  END IF;

  IF p_final_state NOT IN ('failed', 'reconciliation_required') THEN
    RAISE EXCEPTION 'Invalid final abort state: %', p_final_state USING ERRCODE = '22000';
  END IF;

  SELECT status_operation_token, status_version, status_operation_state, is_active
  INTO _current_token, _current_version, _current_state, _current_is_active
  FROM public.profiles
  WHERE id = p_profile_id;

  -- Only abort if token matches
  IF _current_token = p_operation_token THEN
    UPDATE public.profiles
    SET
      status_operation_state = p_final_state,
      status_operation_expires_at = NULL,
      updated_at = now()
    WHERE id = p_profile_id;

    INSERT INTO public.account_status_audit_log (
      profile_id, performed_by, previous_is_active, new_is_active,
      previous_state, new_state, operation_token, status_version, notes
    ) VALUES (
      p_profile_id, _caller, _current_is_active, _current_is_active,
      _current_state, p_final_state, p_operation_token, _current_version,
      coalesce(p_notes, 'Transition aborted to ' || p_final_state)
    );
  ELSE
    RAISE EXCEPTION 'Abort rejected: operation token does not match' USING ERRCODE = '55000';
  END IF;
END;
$$;

ALTER FUNCTION public.abort_account_status_transition(UUID, UUID, TEXT, TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.abort_account_status_transition(UUID, UUID, TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.abort_account_status_transition(UUID, UUID, TEXT, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION public.abort_account_status_transition(UUID, UUID, TEXT, TEXT) TO authenticated;

-- ============================================================================
-- 5. Audited Transactional Operator Reconciliation RPC: reconcile_account_status
-- Provides a strictly audited, token/version-fenced mechanism for an operator
-- to reconcile accounts in 'reconciliation_required' state.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.reconcile_account_status(
  p_profile_id UUID,
  p_expected_token UUID,
  p_expected_version INT,
  p_target_active BOOLEAN,
  p_operator_notes TEXT
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _current_role public.user_role;
  _current_is_active BOOLEAN;
  _current_version INT;
  _current_token UUID;
  _current_state TEXT;
  _new_version INT;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  -- Only active gym owner can execute operator reconciliation
  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can reconcile account status' USING ERRCODE = '42501';
  END IF;

  -- Require substantial operator diagnostic rationale
  IF p_operator_notes IS NULL OR length(trim(p_operator_notes)) < 10 THEN
    RAISE EXCEPTION 'Reconciliation rejected: operator notes must provide at least 10 characters of diagnostic justification'
      USING ERRCODE = '22000';
  END IF;

  SELECT role, is_active, status_version, status_operation_token, status_operation_state
  INTO _current_role, _current_is_active, _current_version, _current_token, _current_state
  FROM public.profiles
  WHERE id = p_profile_id;

  IF _current_role IS NULL THEN
    RAISE EXCEPTION 'Target profile does not exist' USING ERRCODE = '22000';
  END IF;

  IF _current_role = 'owner' AND p_profile_id <> _caller THEN
    RAISE EXCEPTION 'Reconciling the account status of another gym owner is not permitted' USING ERRCODE = '42501';
  END IF;

  -- Reconcile can ONLY be called on profiles in reconciliation_required state
  IF _current_state <> 'reconciliation_required' THEN
    RAISE EXCEPTION 'Reconciliation rejected: profile is in % state, not reconciliation_required', _current_state
      USING ERRCODE = '55000';
  END IF;

  -- Fencing token check
  IF p_expected_token IS NOT NULL AND _current_token IS NOT NULL AND _current_token <> p_expected_token THEN
    RAISE EXCEPTION 'Reconciliation rejected: operation token % does not match expected %', _current_token, p_expected_token
      USING ERRCODE = '55000';
  END IF;

  -- Monotonic version check
  IF p_expected_version IS NOT NULL AND _current_version <> p_expected_version THEN
    RAISE EXCEPTION 'Reconciliation rejected: status version % does not match expected %', _current_version, p_expected_version
      USING ERRCODE = '55000';
  END IF;

  _new_version := coalesce(_current_version, 1) + 1;

  -- Atomically apply operator reconciliation
  UPDATE public.profiles
  SET
    is_active = p_target_active,
    status_version = _new_version,
    status_operation_state = 'completed',
    status_operation_token = NULL,
    status_operation_expires_at = NULL,
    status_requested_active = NULL,
    updated_at = now()
  WHERE id = p_profile_id;

  -- Record permanent audit log entry
  INSERT INTO public.account_status_audit_log (
    profile_id, performed_by, previous_is_active, new_is_active,
    previous_state, new_state, operation_token, status_version, notes
  ) VALUES (
    p_profile_id, _caller, _current_is_active, p_target_active,
    'reconciliation_required', 'completed', p_expected_token, _new_version,
    'Operator Reconciliation: ' || trim(p_operator_notes)
  );
END;
$$;

ALTER FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TEXT) TO authenticated;

COMMIT;

