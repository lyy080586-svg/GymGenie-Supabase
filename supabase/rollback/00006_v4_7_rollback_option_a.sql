-- =============================================================================
-- Migration: 00006_v4_7_rollback_option_a.sql
-- Status: DEPRECATED & UNSAFE — NON-EXECUTABLE ARTIFACT
-- =============================================================================
-- CAUTION / CRITICAL NOTICE:
-- This rollback script is formally classified as UNSAFE and REMOVED from the
-- executable rollback path.
--
-- REASON FOR CLASSIFICATION:
-- Line 70 of this file attempts to restore the historical `profiles_select`
-- policy that contains:
--   `OR EXISTS (SELECT 1 FROM public.conversation_members cm1 ...)`
-- Executing this script would re-introduce the P0 co-participant PII exposure
-- vulnerability, allowing trainees and trainers to view full private profiles
-- (email, phone, etc.) of other gym members.
--
-- DO NOT EXECUTE THIS SCRIPT IN ANY ENVIRONMENT.
-- Use `00007_v4_8_rollback_safe.sql` instead for safe database rollbacks.
-- =============================================================================

-- PREVENT ACCIDENTAL EXECUTION:
DO $$
BEGIN
  RAISE EXCEPTION 'Execution halted: 00006_v4_7_rollback_option_a.sql is a deprecated unsafe script that re-introduces a known P0 privacy vulnerability. Use 00007_v4_8_rollback_safe.sql instead.'
  USING ERRCODE = '55000';
END $$;

BEGIN;

-- 1. Drop conversation_member_profiles view
DROP VIEW IF EXISTS public.conversation_member_profiles CASCADE;

-- 2. Drop assign_trainer_to_trainee RPC
DROP FUNCTION IF EXISTS public.assign_trainer_to_trainee(UUID, UUID);

-- 3. Restore Version 4.6 create_group_conversation RPC
CREATE OR REPLACE FUNCTION public.create_group_conversation(
  p_name TEXT,
  p_member_ids UUID[]
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_caller_id UUID;
  v_conv_id UUID;
  v_member UUID;
BEGIN
  v_caller_id := auth.uid();
  IF v_caller_id IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'User account is deactivated' USING ERRCODE = '42501';
  END IF;

  IF NOT public.is_owner(v_caller_id) THEN
    RAISE EXCEPTION 'Only gym owners can create group conversations' USING ERRCODE = '42501';
  END IF;

  IF p_name IS NULL OR length(trim(p_name)) = 0 THEN
    RAISE EXCEPTION 'Group name cannot be empty' USING ERRCODE = '22000';
  END IF;

  IF p_member_ids IS NULL OR cardinality(p_member_ids) = 0 THEN
    RAISE EXCEPTION 'Group must have at least one member' USING ERRCODE = '22000';
  END IF;

  INSERT INTO public.conversations (type, name, created_by)
  VALUES ('group', trim(p_name), v_caller_id)
  RETURNING id INTO v_conv_id;

  INSERT INTO public.conversation_members (conversation_id, user_id)
  VALUES (v_conv_id, v_caller_id);

  FOREACH v_member IN ARRAY p_member_ids
  LOOP
    IF v_member <> v_caller_id THEN
      INSERT INTO public.conversation_members (conversation_id, user_id)
      VALUES (v_conv_id, v_member)
      ON CONFLICT (conversation_id, user_id) DO NOTHING;
    END IF;
  END LOOP;

  RETURN v_conv_id;
END;
$$;

ALTER FUNCTION public.create_group_conversation(TEXT, UUID[]) OWNER TO postgres;
GRANT EXECUTE ON FUNCTION public.create_group_conversation(TEXT, UUID[]) TO authenticated;

-- 4. Restore Version 4.6 profiles_select RLS policy
DROP POLICY IF EXISTS "profiles_select" ON public.profiles;

CREATE POLICY "profiles_select" ON public.profiles
  FOR SELECT
  TO authenticated
  USING (
    public.is_active_user()
    AND (
      id = auth.uid()
      OR public.is_owner(auth.uid())
      OR (
        role = 'trainee'
        AND public.is_trainer(auth.uid())
        AND public.is_trainee_assigned_to_trainer(id, auth.uid())
      )
      OR EXISTS (
        SELECT 1
        FROM public.conversation_members cm1
        JOIN public.conversation_members cm2
          ON cm1.conversation_id = cm2.conversation_id
        WHERE cm1.user_id = auth.uid()
          AND cm2.user_id = profiles.id
      )
    )
  );

COMMIT;
