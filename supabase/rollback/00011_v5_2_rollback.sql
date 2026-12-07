-- =============================================================================
-- Migration: 00011_v5_2_rollback.sql
-- Classification: CONDITIONAL SAFE ROLLBACK SCRIPT (Database Only)
-- =============================================================================
-- Purpose:
-- Reverts Version 5.2 strict state-machine guards, audit log, and reconciliation RPC
-- back to Version 5.1 baseline.
--
-- Safety & Precondition Policy:
-- 1. Refuses execution if ANY profile has status_operation_state in:
--    ('pending', 'auth_applied', 'reconciliation_required') REGARDLESS of lease expiry.
-- 2. Refuses execution if ANY profile was updated within the last 15 minutes
--    to ensure all asynchronous Edge Function HTTP requests have terminated.
-- 3. If live Auth synchronization cannot be guaranteed, this rollback MUST NOT be run;
--    use the forward-reconciliation procedure instead.
-- =============================================================================

BEGIN;

-- 1. Strict Precondition Verification
DO $$
DECLARE
  _unresolved_count INT;
  _recent_activity_count INT;
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name = 'profiles'
  ) THEN
    -- Check for unresolved or pending operations
    SELECT COUNT(*) INTO _unresolved_count
    FROM public.profiles
    WHERE status_operation_state IN ('pending', 'auth_applied', 'reconciliation_required');

    IF _unresolved_count > 0 THEN
      RAISE EXCEPTION 'Rollback aborted: % profile(s) are in pending, auth_applied, or reconciliation_required state. All profiles must be resolved before rollback.', _unresolved_count
        USING ERRCODE = '55P03';
    END IF;

    -- Check for quiescent cooldown window (15 minutes)
    SELECT COUNT(*) INTO _recent_activity_count
    FROM public.profiles
    WHERE updated_at > now() - interval '15 minutes';

    IF _recent_activity_count > 0 THEN
      RAISE EXCEPTION 'Rollback aborted: % profile(s) were modified within the 15-minute cooldown window. Outstanding HTTP requests may still be in-flight.', _recent_activity_count
        USING ERRCODE = '55P03';
    END IF;
  END IF;
END $$;

-- 2. Drop Version 5.2 Reconciliation RPC
DROP FUNCTION IF EXISTS public.reconcile_account_status(UUID, UUID, INT, BOOLEAN, TEXT);

-- 3. Restore Version 5.1 RPC definitions
-- (Re-creates 00010 versions of begin/commit/abort if needed)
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
  _requested_active BOOLEAN;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can commit account status' USING ERRCODE = '42501';
  END IF;

  SELECT status_operation_token, status_version, status_requested_active
  INTO _current_token, _current_version, _requested_active
  FROM public.profiles
  WHERE id = p_profile_id;

  IF _current_token <> p_operation_token OR _current_version <> p_expected_version THEN
    RAISE EXCEPTION 'Stale transition commit rejected: operation was superseded' USING ERRCODE = '55000';
  END IF;

  UPDATE public.profiles
  SET
    is_active = _requested_active,
    status_operation_state = 'completed',
    status_operation_expires_at = NULL,
    updated_at = now()
  WHERE id = p_profile_id;
END;
$$;

ALTER FUNCTION public.commit_account_status_transition(UUID, UUID, INT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) FROM anon;
GRANT EXECUTE ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) TO authenticated;

-- 4. Drop Audit Log Table
DROP TABLE IF EXISTS public.account_status_audit_log CASCADE;

COMMIT;

