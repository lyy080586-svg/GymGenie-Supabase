-- =============================================================================
-- Migration: 00012_v5_3_rollback.sql
-- Classification: CONDITIONALLY UNSAFE ROLLBACK SCRIPT (Database Only)
-- =============================================================================
-- Safety Notice & Precondition Policy:
-- Rollback from Version 5.3 to Version 5.2 is classified as CONDITIONALLY UNSAFE.
-- Database rollback alone CANNOT guarantee that an asynchronous or stalled Edge
-- Function instance will not subsequently dispatch an un-fenced GoTrue Auth mutation.
--
-- Rollback Preconditions (Must ALL hold):
-- 1. Zero profiles in 'pending', 'auth_applied', or 'reconciliation_required'.
-- 2. Complete Edge Function traffic quiescence: Edge Functions must be stopped,
--    drained, or re-deployed to a version that does not mutate Auth before DB rollback.
-- 3. If any unresolved transitions exist, this rollback transaction WILL ABORT.
--    In that scenario, operators MUST execute the forward reconciliation procedure
--    (reconcile_account_status) rather than rolling back.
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

-- 2. Drop Version 5.3 Reconciliation RPC signature (8 arguments)
DROP FUNCTION IF EXISTS public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TIMESTAMPTZ, BOOLEAN, TIMESTAMPTZ, TEXT);

-- 3. Restore Version 5.2 Reconciliation RPC signature (5 arguments)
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

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can reconcile account status' USING ERRCODE = '42501';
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

  IF p_expected_token IS NOT NULL AND _current_token IS NOT NULL AND _current_token <> p_expected_token THEN
    RAISE EXCEPTION 'Reconciliation rejected: operation token mismatch' USING ERRCODE = '55000';
  END IF;

  IF p_expected_version IS NOT NULL AND _current_version <> p_expected_version THEN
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
    previous_state, new_state, operation_token, status_version, notes
  ) VALUES (
    p_profile_id, p_profile_id, _caller, _current_is_active, p_target_active,
    'reconciliation_required', 'completed', p_expected_token, _new_version,
    'Operator Reconciliation: ' || trim(p_operator_notes)
  );
END;
$$;

ALTER FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TEXT) TO authenticated;

-- 4. Revert Audit Log Table constraints
ALTER TABLE public.account_status_audit_log
  DROP CONSTRAINT IF EXISTS fk_audit_log_profile_id;

ALTER TABLE public.account_status_audit_log
  ADD CONSTRAINT account_status_audit_log_profile_id_fkey
  FOREIGN KEY (profile_id) REFERENCES public.profiles(id) ON DELETE CASCADE;

ALTER TABLE public.account_status_audit_log
  DROP COLUMN IF EXISTS observed_banned_until,
  DROP COLUMN IF EXISTS observed_gymgenie_ban,
  DROP COLUMN IF EXISTS auth_verified_at;

COMMIT;

