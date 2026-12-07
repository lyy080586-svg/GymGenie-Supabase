-- =============================================================================
-- Migration: 00010_v5_1_rollback.sql
-- Classification: CONDITIONAL SAFE ROLLBACK SCRIPT (Database Only)
-- =============================================================================
-- Purpose:
-- Reverts Version 5.1 two-phase durable transition RPCs and profile columns
-- back to the Version 5.0 baseline.
--
-- Security Profile & Preconditions:
-- 1. Precondition Check: Verifies that no in-flight transitions are actively
--    reserved ('pending' or 'auth_applied' with non-expired lease).
-- 2. Restores the Version 5.0 single-phase `begin_account_status_transition`.
-- 3. Drops the Version 5.1 restrictive guards on trainer_profiles and trainee_profiles.
--    NOTE: Reverting these guards re-exposes trainer/trainee profile metadata
--    to queries by deactivated users if their specific table policies permit.
-- =============================================================================

BEGIN;

-- 1. Precondition Check: Prevent rollback if any transition lease is currently active
DO $$
DECLARE
  _active_leases INT;
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'profiles' AND column_name = 'status_operation_state'
  ) THEN
    SELECT COUNT(*) INTO _active_leases
    FROM public.profiles
    WHERE status_operation_state IN ('pending', 'auth_applied')
      AND status_operation_expires_at > now();

    IF _active_leases > 0 THEN
      RAISE EXCEPTION 'Rollback aborted: % account status transition(s) are currently in-flight. Wait for lease expiry or abort them before rolling back.', _active_leases
        USING ERRCODE = '55P03';
    END IF;
  END IF;
END $$;

-- 2. Revert restrictive active-user guards on profile subtables
DROP POLICY IF EXISTS "trainer_profiles_active_user_guard" ON public.trainer_profiles;
DROP POLICY IF EXISTS "trainee_profiles_active_user_guard" ON public.trainee_profiles;

-- 3. Drop Version 5.1 Two-Phase RPCs
DROP FUNCTION IF EXISTS public.begin_account_status_transition(UUID, BOOLEAN, INT);
DROP FUNCTION IF EXISTS public.commit_account_status_transition(UUID, UUID, INT);
DROP FUNCTION IF EXISTS public.abort_account_status_transition(UUID, UUID, TEXT);

-- 4. Restore Version 5.0 single-phase transition RPC
CREATE OR REPLACE FUNCTION public.begin_account_status_transition(
  p_profile_id UUID,
  p_enable BOOLEAN
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _target_role public.user_role;
  _new_token UUID := gen_random_uuid();
  _new_version INT;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can modify account status' USING ERRCODE = '42501';
  END IF;

  IF p_profile_id = _caller AND p_enable = false THEN
    RAISE EXCEPTION 'Gym owner cannot deactivate their own account' USING ERRCODE = '42501';
  END IF;

  SELECT role, status_version INTO _target_role, _new_version
  FROM public.profiles
  WHERE id = p_profile_id;

  IF _target_role IS NULL THEN
    RAISE EXCEPTION 'Target profile does not exist' USING ERRCODE = '22000';
  END IF;

  IF _target_role = 'owner' AND p_profile_id <> _caller THEN
    RAISE EXCEPTION 'Modifying the account status of another gym owner is not permitted' USING ERRCODE = '42501';
  END IF;

  _new_version := coalesce(_new_version, 1) + 1;

  UPDATE public.profiles
  SET
    is_active = p_enable,
    status_version = _new_version,
    status_operation_token = _new_token,
    updated_at = now()
  WHERE id = p_profile_id;

  RETURN _new_token;
END;
$$;

ALTER FUNCTION public.begin_account_status_transition(UUID, BOOLEAN) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN) FROM anon;
GRANT EXECUTE ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN) TO authenticated;

-- 5. Drop Version 5.1 columns & constraint from public.profiles
ALTER TABLE public.profiles
  DROP CONSTRAINT IF EXISTS chk_profiles_status_operation_state,
  DROP COLUMN IF EXISTS status_operation_expires_at,
  DROP COLUMN IF EXISTS status_requested_active,
  DROP COLUMN IF EXISTS status_operation_state;

COMMIT;

