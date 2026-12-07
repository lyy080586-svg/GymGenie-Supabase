-- Migration: 00012_v5_3_auth_timeout_and_reconciliation_integrity.sql
-- Description: GymGenie Version 5.3 Auth-Verified Reconciliation, Mandatory Token/Version Fencing,
-- and Durable Non-Cascading Audit Log.
-- Strictly forward-only; does not modify historical migrations.

BEGIN;

-- ============================================================================
-- 1. Hardened Durable Audit Log Table
-- Audit entries are permanent security records. Deleting a user profile MUST NOT
-- delete its audit history. We replace CASCADE with target_profile_id + SET NULL.
-- ============================================================================

-- 1.1 Add immutable target_profile_id column
ALTER TABLE public.account_status_audit_log
  ADD COLUMN IF NOT EXISTS target_profile_id UUID;

-- 1.2 Backfill target_profile_id from existing profile_id
UPDATE public.account_status_audit_log
SET target_profile_id = profile_id
WHERE target_profile_id IS NULL;

-- 1.3 Make target_profile_id strictly mandatory
ALTER TABLE public.account_status_audit_log
  ALTER COLUMN target_profile_id SET NOT NULL;

-- 1.4 Remove ON DELETE CASCADE and replace with ON DELETE SET NULL on profile_id
ALTER TABLE public.account_status_audit_log
  DROP CONSTRAINT IF EXISTS account_status_audit_log_profile_id_fkey;

ALTER TABLE public.account_status_audit_log
  ALTER COLUMN profile_id DROP NOT NULL;

ALTER TABLE public.account_status_audit_log
  ADD CONSTRAINT fk_audit_log_profile_id
  FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE SET NULL;

-- 1.5 Add observation columns for reconciliation verification
ALTER TABLE public.account_status_audit_log
  ADD COLUMN IF NOT EXISTS observed_banned_until TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS observed_gymgenie_ban BOOLEAN,
  ADD COLUMN IF NOT EXISTS auth_verified_at TIMESTAMPTZ;

-- 1.6 Audit Table Privileges & Retention Comment
COMMENT ON TABLE public.account_status_audit_log IS
  'Immutable security audit log with 7-year retention policy. Profile deletion sets profile_id NULL while preserving target_profile_id and audit trail.';

REVOKE ALL ON TABLE public.account_status_audit_log FROM PUBLIC;
REVOKE ALL ON TABLE public.account_status_audit_log FROM anon;
REVOKE INSERT, UPDATE, DELETE ON TABLE public.account_status_audit_log FROM authenticated;
GRANT SELECT ON TABLE public.account_status_audit_log TO authenticated;

-- ============================================================================
-- 2. Auth-Verified Operator Reconciliation RPC: reconcile_account_status
-- P0 Fixes:
-- - Token and version are MANDATORY (NULL strictly rejected).
-- - Compares live Auth observations against intended target state before DB mutation.
-- - Requires fresh auth_verified_at timestamp (within 2 minutes).
-- - Refuses execution if Auth state diverges from requested active target.
-- - Permanently advances version, clears token, and records full diagnostic audit entry.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.reconcile_account_status(
  p_profile_id UUID,
  p_expected_token UUID,
  p_expected_version INT,
  p_target_active BOOLEAN,
  p_observed_banned_until TIMESTAMPTZ,
  p_observed_gymgenie_ban BOOLEAN,
  p_auth_verified_at TIMESTAMPTZ,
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

  -- 1. Authorization: Only active gym owner can execute reconciliation
  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can reconcile account status' USING ERRCODE = '42501';
  END IF;

  -- 2. Mandatory Parameter Validation (P0-3: Never allow NULL token or version)
  IF p_expected_token IS NULL THEN
    RAISE EXCEPTION 'Reconciliation rejected: expected operation token cannot be null' USING ERRCODE = '22000';
  END IF;

  IF p_expected_version IS NULL THEN
    RAISE EXCEPTION 'Reconciliation rejected: expected status version cannot be null' USING ERRCODE = '22000';
  END IF;

  IF p_auth_verified_at IS NULL THEN
    RAISE EXCEPTION 'Reconciliation rejected: auth verification timestamp cannot be null' USING ERRCODE = '22000';
  END IF;

  -- Verify freshness of auth verification timestamp (must be within last 2 minutes and not in future)
  IF p_auth_verified_at > now() + interval '5 seconds' OR p_auth_verified_at < now() - interval '2 minutes' THEN
    RAISE EXCEPTION 'Reconciliation rejected: auth verification timestamp (%) is stale or in the future', p_auth_verified_at
      USING ERRCODE = '55001';
  END IF;

  -- Require substantial operator diagnostic rationale
  IF p_operator_notes IS NULL OR length(trim(p_operator_notes)) < 10 THEN
    RAISE EXCEPTION 'Reconciliation rejected: operator notes must provide at least 10 characters of diagnostic justification'
      USING ERRCODE = '22000';
  END IF;

  -- 3. Target Profile Fetch & Validation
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

  -- Profile must be in reconciliation_required state
  IF _current_state <> 'reconciliation_required' THEN
    RAISE EXCEPTION 'Reconciliation rejected: profile is in % state, not reconciliation_required', _current_state
      USING ERRCODE = '55000';
  END IF;

  -- Fencing token check (mandatory exact match)
  IF _current_token IS NULL OR _current_token <> p_expected_token THEN
    RAISE EXCEPTION 'Reconciliation rejected: operation token % does not match expected %', _current_token, p_expected_token
      USING ERRCODE = '55000';
  END IF;

  -- Monotonic version check (mandatory exact match)
  IF _current_version <> p_expected_version THEN
    RAISE EXCEPTION 'Reconciliation rejected: status version % does not match expected %', _current_version, p_expected_version
      USING ERRCODE = '55000';
  END IF;

  -- 4. P0-2: Verify observed Auth state is consistent with operator's requested state
  IF p_target_active = false THEN
    -- Deactivation target requires an active Auth ban
    IF p_observed_banned_until IS NULL OR p_observed_banned_until <= p_auth_verified_at THEN
      RAISE EXCEPTION 'Reconciliation rejected: intended deactivation requires active Auth ban, but observed Auth is unbanned (banned_until: %)',
        p_observed_banned_until USING ERRCODE = '55002';
    END IF;
  ELSE
    -- Activation target requires gymgenie_ban to be cleared
    IF p_observed_gymgenie_ban = true THEN
      RAISE EXCEPTION 'Reconciliation rejected: intended activation requires gymgenie_ban to be cleared, but gymgenie_ban was observed present'
        USING ERRCODE = '55002';
    END IF;

    -- If Auth is banned while requesting activation, requires explicit administrative ban preservation notes
    IF p_observed_banned_until IS NOT NULL AND p_observed_banned_until > p_auth_verified_at THEN
      IF NOT (p_operator_notes ILIKE '%preserve%' OR p_operator_notes ILIKE '%admin%') THEN
        RAISE EXCEPTION 'Reconciliation rejected: active Auth ban observed while requesting active status; requires explicit administrative ban justification in notes'
          USING ERRCODE = '55002';
      END IF;
    END IF;
  END IF;

  -- 5. Atomically apply operator reconciliation
  _new_version := coalesce(_current_version, 1) + 1;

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

  -- 6. Record permanent durable audit entry
  INSERT INTO public.account_status_audit_log (
    profile_id, target_profile_id, performed_by, previous_is_active, new_is_active,
    previous_state, new_state, operation_token, status_version, notes,
    observed_banned_until, observed_gymgenie_ban, auth_verified_at
  ) VALUES (
    p_profile_id, p_profile_id, _caller, _current_is_active, p_target_active,
    'reconciliation_required', 'completed', p_expected_token, _new_version,
    'Operator Reconciliation: ' || trim(p_operator_notes),
    p_observed_banned_until, p_observed_gymgenie_ban, p_auth_verified_at
  );
END;
$$;

ALTER FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, TEXT) TO authenticated;

-- ============================================================================
-- 3. Update Audit Inserts in begin / commit / abort to populate target_profile_id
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

  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can modify account status' USING ERRCODE = '42501';
  END IF;

  IF p_profile_id = _caller AND p_requested_active = false THEN
    RAISE EXCEPTION 'Gym owner cannot deactivate their own account' USING ERRCODE = '42501';
  END IF;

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

  IF _current_state = 'reconciliation_required' THEN
    RAISE EXCEPTION 'Profile is in reconciliation_required state and locked. An operator must reconcile this profile before any new transitions can begin.'
      USING ERRCODE = '55002';
  END IF;

  IF _current_state IN ('pending', 'auth_applied') THEN
    IF _current_expires > now() THEN
      RAISE EXCEPTION 'Concurrent account transition already in progress for this profile' USING ERRCODE = '55P03';
    ELSE
      UPDATE public.profiles
      SET
        status_operation_state = 'reconciliation_required',
        updated_at = now()
      WHERE id = p_profile_id;

      INSERT INTO public.account_status_audit_log (
        profile_id, target_profile_id, performed_by, previous_is_active, new_is_active,
        previous_state, new_state, operation_token, status_version, notes
      ) VALUES (
        p_profile_id, p_profile_id, _caller, _current_is_active, _current_is_active,
        _current_state, 'reconciliation_required', _current_token, _current_version,
        'Automatic escalation: previous transition lease expired while still in ' || _current_state || ' state'
      );

      RAISE EXCEPTION 'Previous operation expired without completing. Profile automatically escalated to reconciliation_required to prevent overlapping Auth writes.'
        USING ERRCODE = '55002';
    END IF;
  END IF;

  _new_version := coalesce(_current_version, 1) + 1;
  _lease_expires := now() + (least(greatest(p_lease_seconds, 5), 60) || ' seconds')::interval;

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
    profile_id, target_profile_id, performed_by, previous_is_active, new_is_active,
    previous_state, new_state, operation_token, status_version, notes
  ) VALUES (
    p_profile_id, p_profile_id, _caller, _current_is_active, _current_is_active,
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

  IF _current_token IS NULL OR _current_token <> p_operation_token THEN
    RAISE EXCEPTION 'Stale transition commit rejected: operation token does not match' USING ERRCODE = '55000';
  END IF;

  IF _current_version <> p_expected_version THEN
    RAISE EXCEPTION 'Stale transition commit rejected: expected version % does not match current version %', p_expected_version, _current_version
      USING ERRCODE = '55000';
  END IF;

  IF _current_state NOT IN ('pending', 'auth_applied') THEN
    RAISE EXCEPTION 'Commit rejected: operation state is %, expected pending', _current_state USING ERRCODE = '55000';
  END IF;

  IF _current_expires IS NULL OR _current_expires <= now() THEN
    RAISE EXCEPTION 'Commit rejected: operation lease expired at %', _current_expires USING ERRCODE = '55001';
  END IF;

  IF _requested_active IS NULL THEN
    RAISE EXCEPTION 'Commit rejected: requested active state is null' USING ERRCODE = '22000';
  END IF;

  UPDATE public.profiles
  SET
    is_active = _requested_active,
    status_operation_state = 'completed',
    status_operation_expires_at = NULL,
    updated_at = now()
  WHERE id = p_profile_id;

  INSERT INTO public.account_status_audit_log (
    profile_id, target_profile_id, performed_by, previous_is_active, new_is_active,
    previous_state, new_state, operation_token, status_version, notes
  ) VALUES (
    p_profile_id, p_profile_id, _caller, _current_is_active, _requested_active,
    _current_state, 'completed', p_operation_token, p_expected_version,
    'Commit finalized: is_active set to ' || _requested_active::text
  );
END;
$$;

ALTER FUNCTION public.commit_account_status_transition(UUID, UUID, INT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) FROM anon;
GRANT EXECUTE ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) TO authenticated;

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

  IF _current_token = p_operation_token THEN
    UPDATE public.profiles
    SET
      status_operation_state = p_final_state,
      status_operation_expires_at = NULL,
      updated_at = now()
    WHERE id = p_profile_id;

    INSERT INTO public.account_status_audit_log (
      profile_id, target_profile_id, performed_by, previous_is_active, new_is_active,
      previous_state, new_state, operation_token, status_version, notes
    ) VALUES (
      p_profile_id, p_profile_id, _caller, _current_is_active, _current_is_active,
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

COMMIT;

