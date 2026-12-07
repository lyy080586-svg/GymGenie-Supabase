-- =============================================================================
-- GymGenie — Option A Rollback Script (Pre-Version 4.5 State)
-- =============================================================================
-- Migration: 00004_rollback_option_a.sql
-- Description:
--   Rolls back 00004_secure_profiles_and_grants.sql to baseline schema state.
--   Restores original policies, table-level permissions, and helper functions.
-- =============================================================================

BEGIN;

-- 1. Revoke explicit column-level privileges added by 00004
REVOKE UPDATE (last_read_at) ON TABLE public.conversation_members FROM authenticated;

-- 2. Restore historical table privileges
GRANT ALL ON TABLE public.conversation_members TO authenticated;
GRANT ALL ON TABLE public.messages TO authenticated;
GRANT ALL ON TABLE public.conversations TO authenticated;
GRANT ALL ON TABLE public.user_preferences TO authenticated;
GRANT ALL ON TABLE public.trainer_assignments TO authenticated;

-- 3. Restore original profiles_select RLS policy
DROP POLICY IF EXISTS profiles_select ON public.profiles;
CREATE POLICY profiles_select ON public.profiles
  FOR SELECT USING (true);

-- 4. Restore original helper functions
CREATE OR REPLACE FUNCTION public.get_user_role(user_id UUID)
RETURNS user_role AS $$
  SELECT role FROM public.profiles WHERE id = user_id;
$$ LANGUAGE sql SECURITY DEFINER STABLE;

CREATE OR REPLACE FUNCTION public.is_owner(user_id UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS(SELECT 1 FROM public.profiles WHERE id = user_id AND role = 'owner');
$$ LANGUAGE sql SECURITY DEFINER STABLE;

CREATE OR REPLACE FUNCTION public.is_trainer_of(p_trainer_id UUID, p_trainee_id UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS(
    SELECT 1
    FROM public.trainer_assignments
    WHERE trainer_assignments.trainer_id  = p_trainer_id
      AND trainer_assignments.trainee_id  = p_trainee_id
      AND trainer_assignments.is_active   = true
  );
$$ LANGUAGE sql SECURITY DEFINER STABLE;

-- 5. Drop new RPCs and views introduced in Version 4.5
DROP VIEW IF EXISTS public.trainer_directory;
DROP FUNCTION IF EXISTS public.is_active_user(UUID);
DROP FUNCTION IF EXISTS public.create_direct_conversation(UUID, UUID);
DROP FUNCTION IF EXISTS public.create_group_conversation(TEXT, UUID[]);
DROP FUNCTION IF EXISTS public.assign_trainer_to_trainee(UUID, UUID);
DROP FUNCTION IF EXISTS public.terminate_trainer_assignment(UUID);
DROP FUNCTION IF EXISTS public.set_account_status(UUID, BOOLEAN);

-- 6. Drop unique index on direct_user_pair
DROP INDEX IF EXISTS public.ux_conversations_direct_user_pair;

COMMIT;

