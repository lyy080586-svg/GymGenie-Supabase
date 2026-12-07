-- Rollback Migration: 00014_v5_5_rollback.sql
-- Description: Reverts GymGenie Version 5.5 complete auth state verification and returns to Version 5.4 state.
-- Safety Classification: CONDITIONALLY UNSAFE
-- Risk Factors:
-- 1. Drops newly added audit columns (auth_login_allowed, observed_ban_type, escalation_verified),
--    which causes loss of login session distinction and escalation verification history.
-- 2. Restores reconcile_account_status to 9-argument Version 5.4 signature.
-- 3. Pre-flight check strictly aborts if any profile is actively pending, auth_applied, or locked
--    in reconciliation_required.

BEGIN;

-- ============================================================================
-- 1. Pre-Flight Safety Checks (Mandatory)
-- ============================================================================

DO $$
DECLARE
  _unresolved_count INT;
BEGIN
  SELECT count(*)
  INTO _unresolved_count
  FROM public.profiles
  WHERE status_operation_state IN ('pending', 'auth_applied', 'reconciliation_required');

  IF _unresolved_count > 0 THEN
    RAISE EXCEPTION 'Rollback aborted: % profile(s) are currently in an active or unresolved transition state. All accounts must be quiescent before rollback.',
      _unresolved_count USING ERRCODE = '55P03';
  END IF;
END $$;

-- ============================================================================
-- 2. Restore reconcile_account_status to 00013 Signature (9 Arguments)
-- ============================================================================

DROP FUNCTION IF EXISTS public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT, BOOLEAN, TEXT);

CREATE OR REPLACE FUNCTION public.reconcile_account_status(
  p_profile_id UUID,
  p_expected_token UUID,
  p_expected_version INT,
  p_target_active BOOLEAN,
  p_observed_banned_until TIMESTAMPTZ,
  p_observed_gymgenie_ban BOOLEAN,
  p_auth_verified_at TIMESTAMPTZ,
  p_administrative_ban_override BOOLEAN,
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
  _admin_ban_active BOOLEAN;
BEGIN
  IF p_expected_token IS NULL THEN
    RAISE EXCEPTION 'Reconciliation rejected: expected operation token cannot be null' USING ERRCODE = '22000';
  END IF;

  IF p_expected_version IS NULL THEN
    RAISE EXCEPTION 'Reconciliation rejected: expected status version cannot be null' USING ERRCODE = '22000';
  END IF;

  IF p_auth_verified_at IS NULL THEN
    RAISE EXCEPTION 'Reconciliation rejected: auth verification timestamp cannot be null' USING ERRCODE = '22000';
  END IF;

  IF p_auth_verified_at > now() + interval '5 seconds' OR p_auth_verified_at < now() - interval '2 minutes' THEN
    RAISE EXCEPTION 'Reconciliation rejected: auth verification timestamp (%) is stale or in the future', p_auth_verified_at
      USING ERRCODE = '55001';
  END IF;

  IF p_operator_notes IS NULL OR length(trim(p_operator_notes)) < 10 THEN
    RAISE EXCEPTION 'Reconciliation rejected: operator notes must provide at least 10 characters of diagnostic justification'
      USING ERRCODE = '22000';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  SELECT role, is_active, status_version, status_operation_token, status_operation_state
  INTO _current_role, _current_is_active, _current_version, _current_token, _current_state
  FROM public.profiles
  WHERE id = p_profile_id;

  IF _current_role IS NULL THEN
    RAISE EXCEPTION 'Target profile does not exist' USING ERRCODE = '22000';
  END IF;

  IF _caller IS NOT NULL AND _current_role = 'owner' AND p_profile_id <> _caller THEN
    RAISE EXCEPTION 'Reconciling the account status of another gym owner is not permitted' USING ERRCODE = '42501';
  END IF;

  IF _current_state <> 'reconciliation_required' THEN
    RAISE EXCEPTION 'Reconciliation rejected: profile is in % state, not reconciliation_required', _current_state
      USING ERRCODE = '55000';
  END IF;

  IF _current_token IS NULL OR _current_token <> p_expected_token THEN
    RAISE EXCEPTION 'Reconciliation rejected: operation token % does not match expected %', _current_token, p_expected_token
      USING ERRCODE = '55000';
  END IF;

  IF _current_version <> p_expected_version THEN
    RAISE EXCEPTION 'Reconciliation rejected: status version % does not match expected %', _current_version, p_expected_version
      USING ERRCODE = '55000';
  END IF;

  _admin_ban_active := Boolean(p_observed_banned_until IS NOT NULL AND p_observed_banned_until > p_auth_verified_at);

  IF p_target_active = false THEN
    IF NOT _admin_ban_active THEN
      RAISE EXCEPTION 'Reconciliation rejected: intended deactivation requires active Auth ban, but observed Auth is unbanned (banned_until: %)',
        p_observed_banned_until USING ERRCODE = '55002';
    END IF;
  ELSE
    IF p_observed_gymgenie_ban = true THEN
      RAISE EXCEPTION 'Reconciliation rejected: intended activation requires gymgenie_ban to be cleared, but gymgenie_ban was observed present'
        USING ERRCODE = '55002';
    END IF;

    IF _admin_ban_active AND coalesce(p_administrative_ban_override, false) = false THEN
      RAISE EXCEPTION 'Reconciliation rejected: Profile has an active administrative Auth ban until %. Explicit administrative_ban_override is required to activate application eligibility while an administrative ban is in effect.',
        p_observed_banned_until USING ERRCODE = '55002';
    END IF;
  END IF;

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

  INSERT INTO public.account_status_audit_log (
    profile_id, target_profile_id, performed_by, previous_is_active, new_is_active,
    previous_state, new_state, operation_token, status_version, notes,
    observed_banned_until, observed_gymgenie_ban, auth_verified_at,
    administrative_ban_preserved
  ) VALUES (
    p_profile_id, p_profile_id, coalesce(_caller, p_profile_id), _current_is_active, p_target_active,
    'reconciliation_required', 'completed', p_expected_token, _new_version,
    'Server-Authoritative Reconciliation: ' || trim(p_operator_notes),
    p_observed_banned_until, p_observed_gymgenie_ban, p_auth_verified_at,
    _admin_ban_active
  );
END;
$$;

ALTER FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT) FROM anon;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT) TO service_role;

-- ============================================================================
-- 3. Restore abort_account_status_transition to Authenticated-Only Role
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

-- ============================================================================
-- 4. Revert Audit Table Columns (Data Loss Warning)
-- ============================================================================

ALTER TABLE public.account_status_audit_log
  DROP COLUMN IF EXISTS auth_login_allowed,
  DROP COLUMN IF EXISTS observed_ban_type,
  DROP COLUMN IF EXISTS escalation_verified;

COMMIT;
