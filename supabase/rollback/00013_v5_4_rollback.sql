-- =============================================================================
-- Migration: 00013_v5_4_rollback.sql
-- Classification: CONDITIONALLY UNSAFE ROLLBACK SCRIPT (Database Only)
-- =============================================================================
-- Purpose:
-- Reverts Version 5.4 server-authoritative reconciliation RPC and audit columns
-- back to the Version 5.3 baseline.
--
-- Safety Notice & Precondition Policy:
-- Rollback is classified as CONDITIONALLY UNSAFE.
-- 1. Precondition Check: Aborts if ANY profile has status_operation_state in
--    ('pending', 'auth_applied', 'reconciliation_required').
-- 2. Restores the Version 5.3 8-argument reconcile_account_status RPC.
-- 3. Drops the administrative_ban_preserved column from account_status_audit_log.
-- =============================================================================

BEGIN;

-- 1. Precondition Check: Prevent rollback if any transition is unresolved
DO $$
DECLARE
  _unresolved_count INT;
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name = 'profiles'
  ) THEN
    SELECT COUNT(*) INTO _unresolved_count
    FROM public.profiles
    WHERE status_operation_state IN ('pending', 'auth_applied', 'reconciliation_required');

    IF _unresolved_count > 0 THEN
      RAISE EXCEPTION 'Rollback aborted: % profile(s) remain unresolved (pending, auth_applied, or reconciliation_required). All profiles must be reconciled forward before rollback.', _unresolved_count
        USING ERRCODE = '55P03';
    END IF;
  END IF;
END $$;

-- 2. Drop Version 5.4 9-argument signature
DROP FUNCTION IF EXISTS public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT);

-- 3. Restore Version 5.3 8-argument signature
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

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can reconcile account status' USING ERRCODE = '42501';
  END IF;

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
    RAISE EXCEPTION 'Reconciliation rejected: operator notes must provide at least 10 characters' USING ERRCODE = '22000';
  END IF;

  SELECT role, is_active, status_version, status_operation_token, status_operation_state
  INTO _current_role, _current_is_active, _current_version, _current_token, _current_state
  FROM public.profiles
  WHERE id = p_profile_id;

  IF _current_role IS NULL THEN
    RAISE EXCEPTION 'Target profile does not exist' USING ERRCODE = '22000';
  END IF;

  IF _current_state <> 'reconciliation_required' THEN
    RAISE EXCEPTION 'Reconciliation rejected: profile is in % state, not reconciliation_required', _current_state USING ERRCODE = '55000';
  END IF;

  IF _current_token IS NULL OR _current_token <> p_expected_token THEN
    RAISE EXCEPTION 'Reconciliation rejected: operation token mismatch' USING ERRCODE = '55000';
  END IF;

  IF _current_version <> p_expected_version THEN
    RAISE EXCEPTION 'Reconciliation rejected: status version mismatch' USING ERRCODE = '55000';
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

-- 4. Drop administrative_ban_preserved column
ALTER TABLE public.account_status_audit_log
  DROP COLUMN IF EXISTS administrative_ban_preserved;

COMMIT;

