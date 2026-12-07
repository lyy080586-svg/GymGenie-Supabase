-- =============================================================================
-- GymGenie — Version 4.6 Rollback Script (Option A)
-- =============================================================================
-- Migration: 00005_v4_6_rollback_option_a.sql
-- Classification: DATABASE-ONLY ROLLBACK
--
-- WARNING:
-- This rollback script reverts database objects introduced in 00005_v4_6_security_remediation.sql
-- to the pre-4.6 baseline state. It is NOT AN APPLICATION ROLLBACK.
--
-- APPLICATION BREAKAGE WARNING:
-- If executed while frontend v4.6 or Edge Functions are deployed:
--   1. Dropping `conversation_member_profiles` will break Realtime chat message rendering in chatService.ts.
--   2. Removing `ux_trainer_assignments_active_trainee` removes declarative duplicate assignment protection.
--   3. Reverting `is_active_user()` will restore the single-argument probing vector if is_active_user(UUID) is recreated.
--
-- Coordinated Rollback Order:
--   1. Revert Frontend and Edge Function deployments to Version 4.5.
--   2. Execute this database-only rollback.
-- =============================================================================

BEGIN;

-- 1. Preflight Safety Check
DO $$
BEGIN
  RAISE NOTICE 'Executing Version 4.6 Option A (Database-Only Rollback)...';
END $$;

-- 2. Drop Version 4.6 Views and Indexes
DROP VIEW IF EXISTS public.conversation_member_profiles;
DROP INDEX IF EXISTS public.ux_trainer_assignments_active_trainee;

-- 3. Restore is_active_user(UUID) (Pre-4.6 Version 4.5 state) with explicit ACLs
DROP FUNCTION IF EXISTS public.is_active_user();

CREATE OR REPLACE FUNCTION public.is_active_user(p_user_id UUID DEFAULT auth.uid())
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public
AS $$
DECLARE
  _active BOOLEAN;
BEGIN
  IF p_user_id IS NULL THEN
    RETURN false;
  END IF;
  SELECT is_active INTO _active FROM public.profiles WHERE id = p_user_id;
  RETURN COALESCE(_active, false);
END;
$$;

REVOKE ALL ON FUNCTION public.is_active_user(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.is_active_user(UUID) FROM anon;
GRANT EXECUTE ON FUNCTION public.is_active_user(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_active_user(UUID) TO service_role;

-- 4. Revert Function Definitions to 00004 Signatures
CREATE OR REPLACE FUNCTION public.set_account_status(
  p_profile_id UUID,
  p_enable BOOLEAN
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = _caller AND role = 'owner') THEN
    RAISE EXCEPTION 'Only the gym owner can modify account status';
  END IF;

  UPDATE public.profiles
  SET is_active = p_enable, updated_at = now()
  WHERE id = p_profile_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Profile not found: %', p_profile_id;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.set_account_status(UUID, BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.set_account_status(UUID, BOOLEAN) TO authenticated;

COMMIT;

