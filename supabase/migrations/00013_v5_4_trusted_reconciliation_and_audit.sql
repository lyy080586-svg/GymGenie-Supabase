-- Migration: 00013_v5_4_trusted_reconciliation_and_audit.sql
-- Description: GymGenie Version 5.4 Server-Authoritative Reconciliation, Typed Ban Override,
-- Post-Commit Inspection Support, and Audit Log Immutability.
-- Strictly forward-only; does not modify historical migrations.

BEGIN;

-- ============================================================================
-- 1. Audit Log Hardening & Typed Administrative Ban Preservation
-- ============================================================================

-- Add explicit boolean column to track administrative ban preservation
ALTER TABLE public.account_status_audit_log
  ADD COLUMN IF NOT EXISTS administrative_ban_preserved BOOLEAN NOT NULL DEFAULT false;

-- Explicitly revoke direct write access from authenticated and public
REVOKE ALL ON TABLE public.account_status_audit_log FROM PUBLIC;
REVOKE ALL ON TABLE public.account_status_audit_log FROM anon;
REVOKE INSERT, UPDATE, DELETE ON TABLE public.account_status_audit_log FROM authenticated;

-- Only authenticated gym owners can SELECT audit records (via RLS)
GRANT SELECT ON TABLE public.account_status_audit_log TO authenticated;
-- service_role retains full maintenance access
GRANT ALL ON TABLE public.account_status_audit_log TO service_role;

-- Ensure RLS is active
ALTER TABLE public.account_status_audit_log ENABLE ROW LEVEL SECURITY;

-- ============================================================================
-- 2. Server-Authoritative Reconciliation RPC: reconcile_account_status
-- P0 Remediations:
-- 1. REVOKE direct EXECUTE from authenticated, anon, and PUBLIC.
--    Reconciliation CANNOT be executed directly by client sessions.
-- 2. GRANT EXECUTE ONLY TO service_role (invoked exclusively by trusted Edge Function).
-- 3. Replace text matching ('%preserve%', '%admin%') with explicit typed boolean:
--    p_administrative_ban_override BOOLEAN.
-- 4. Mandatory token and version matching.
-- 5. Verification timestamp freshness assertion.
-- ============================================================================

-- Drop old signature from 00012
DROP FUNCTION IF EXISTS public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, TEXT);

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
  -- 1. Mandatory Parameter Validation
  IF p_expected_token IS NULL THEN
    RAISE EXCEPTION 'Reconciliation rejected: expected operation token cannot be null' USING ERRCODE = '22000';
  END IF;

  IF p_expected_version IS NULL THEN
    RAISE EXCEPTION 'Reconciliation rejected: expected status version cannot be null' USING ERRCODE = '22000';
  END IF;

  IF p_auth_verified_at IS NULL THEN
    RAISE EXCEPTION 'Reconciliation rejected: auth verification timestamp cannot be null' USING ERRCODE = '22000';
  END IF;

  -- Verification must be fresh (within 2 minutes and not in future)
  IF p_auth_verified_at > now() + interval '5 seconds' OR p_auth_verified_at < now() - interval '2 minutes' THEN
    RAISE EXCEPTION 'Reconciliation rejected: auth verification timestamp (%) is stale or in the future', p_auth_verified_at
      USING ERRCODE = '55001';
  END IF;

  IF p_operator_notes IS NULL OR length(trim(p_operator_notes)) < 10 THEN
    RAISE EXCEPTION 'Reconciliation rejected: operator notes must provide at least 10 characters of diagnostic justification'
      USING ERRCODE = '22000';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  -- 2. Target Profile Validation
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

  -- 3. Strict Consistency Checks between Observed Auth State and Target State
  _admin_ban_active := Boolean(p_observed_banned_until IS NOT NULL AND p_observed_banned_until > p_auth_verified_at);

  IF p_target_active = false THEN
    -- Deactivation requires that Auth is actually banned
    IF NOT _admin_ban_active THEN
      RAISE EXCEPTION 'Reconciliation rejected: intended deactivation requires active Auth ban, but observed Auth is unbanned (banned_until: %)',
        p_observed_banned_until USING ERRCODE = '55002';
    END IF;
  ELSE
    -- Activation requires that GymGenie application ban metadata is removed
    IF p_observed_gymgenie_ban = true THEN
      RAISE EXCEPTION 'Reconciliation rejected: intended activation requires gymgenie_ban to be cleared, but gymgenie_ban was observed present'
        USING ERRCODE = '55002';
    END IF;

    -- If an independent administrative Auth ban is active while activating application status:
    -- Requires explicit typed boolean override (NO fuzzy string matching on notes!)
    IF _admin_ban_active AND coalesce(p_administrative_ban_override, false) = false THEN
      RAISE EXCEPTION 'Reconciliation rejected: Profile has an active administrative Auth ban until %. Explicit administrative_ban_override is required to activate application eligibility while an administrative ban is in effect.',
        p_observed_banned_until USING ERRCODE = '55002';
    END IF;
  END IF;

  -- 4. Apply State Transition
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

  -- 5. Record Permanent Audit Log Entry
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

-- P0 FIX: Revoke direct execution from ALL client roles. Only service_role (trusted Edge Function) can execute.
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT) FROM anon;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TEXT) TO service_role;

COMMIT;

