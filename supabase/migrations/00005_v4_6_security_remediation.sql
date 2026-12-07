-- =============================================================================
-- GymGenie — Version 4.6 P0 Security Remediation & Schema Hardening
-- =============================================================================
-- Migration: 00005_v4_6_security_remediation.sql
-- Description:
--   1. Replaces probing is_active_user(UUID) with zero-argument public.is_active_user()
--   2. Enforces partial unique index on trainer_assignments(trainee_id) WHERE is_active = true
--   3. Adds preflight reconciliation for duplicate active trainer assignments
--   4. Hardens set_account_status RPC with owner self-deactivation guard and role validation
--   5. Implements comprehensive inactive-user RLS across all application domains & storage
--   6. Secures create_group_conversation: enforces owner role, active-trainer-only membership, and size bounds
--   7. Creates public.conversation_member_profiles safe projection view to eliminate PII leakage in chat
--   8. Deterministic ACLs and function grants (empty search_path, explicit PUBLIC/anon revokes)
-- =============================================================================

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. P0-1: Zero-Argument Active-User Helper Function
-- -----------------------------------------------------------------------------

-- Drop the old probing-prone function signature with UUID argument
DROP FUNCTION IF EXISTS public.is_active_user(UUID);

-- Create hardened zero-argument helper deriving identity solely from auth.uid()
CREATE OR REPLACE FUNCTION public.is_active_user()
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
DECLARE
  _uid UUID := auth.uid();
  _active BOOLEAN;
BEGIN
  IF _uid IS NULL THEN
    RETURN false;
  END IF;

  SELECT p.is_active INTO _active
  FROM public.profiles p
  WHERE p.id = _uid;

  RETURN COALESCE(_active, false);
END;
$$;

COMMENT ON FUNCTION public.is_active_user() IS
  'Securely checks if the currently authenticated session caller is active without parameter probing.';

-- Revoke all default execution permissions from PUBLIC and anon
REVOKE ALL ON FUNCTION public.is_active_user() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.is_active_user() FROM anon;

-- Grant execution strictly to authenticated and service_role
GRANT EXECUTE ON FUNCTION public.is_active_user() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_active_user() TO service_role;


-- -----------------------------------------------------------------------------
-- 2. P0-2: Enforce Single Active Trainer Assignment per Trainee
-- -----------------------------------------------------------------------------

-- Preflight Audit & Deterministic Reconciliation
DO $$
DECLARE
  v_dup_count INTEGER;
BEGIN
  SELECT COUNT(*) INTO v_dup_count FROM (
    SELECT trainee_id
    FROM public.trainer_assignments
    WHERE is_active = true
    GROUP BY trainee_id
    HAVING COUNT(*) > 1
  ) dups;

  IF v_dup_count > 0 THEN
    RAISE NOTICE 'Found % trainees with multiple active trainer assignments. Reconciling to newest assignment...', v_dup_count;

    -- Deactivate older active assignments, keeping only the most recently assigned row
    UPDATE public.trainer_assignments ta
    SET is_active = false
    WHERE ta.is_active = true
      AND ta.id NOT IN (
        SELECT DISTINCT ON (trainee_id) id
        FROM public.trainer_assignments
        WHERE is_active = true
        ORDER BY trainee_id, assigned_at DESC, id DESC
      );
  END IF;
END $$;

-- Partial unique index guaranteeing at most one active assignment per trainee
CREATE UNIQUE INDEX IF NOT EXISTS ux_trainer_assignments_active_trainee
  ON public.trainer_assignments (trainee_id)
  WHERE is_active = true;

-- Restrict direct DML on trainer_assignments from authenticated role
REVOKE INSERT, UPDATE, DELETE ON TABLE public.trainer_assignments FROM authenticated;
REVOKE ALL ON TABLE public.trainer_assignments FROM PUBLIC;
GRANT SELECT ON TABLE public.trainer_assignments TO authenticated;

-- Hardened concurrency-safe assign_trainer_to_trainee
CREATE OR REPLACE FUNCTION public.assign_trainer_to_trainee(
  p_trainer_id UUID,
  p_trainee_id UUID
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _assignment_id UUID;
  _trainer_role public.user_role;
  _trainee_role public.user_role;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can assign trainers';
  END IF;

  -- Validate participant existence and roles
  SELECT role INTO _trainer_role FROM public.profiles WHERE id = p_trainer_id AND is_active = true;
  IF _trainer_role IS NULL OR _trainer_role <> 'trainer' THEN
    RAISE EXCEPTION 'Invalid trainer: target user is not an active trainer';
  END IF;

  SELECT role INTO _trainee_role FROM public.profiles WHERE id = p_trainee_id AND is_active = true;
  IF _trainee_role IS NULL OR _trainee_role <> 'trainee' THEN
    RAISE EXCEPTION 'Invalid trainee: target user is not an active trainee';
  END IF;

  -- Serialize per trainee to prevent concurrent conflicting writes
  PERFORM pg_advisory_xact_lock(hashtext('trainee_assignment:' || p_trainee_id::text)::bigint);

  -- Deactivate previous active assignment
  UPDATE public.trainer_assignments
  SET is_active = false
  WHERE trainee_id = p_trainee_id AND is_active = true;

  -- Insert new assignment
  INSERT INTO public.trainer_assignments (trainer_id, trainee_id, assigned_by, is_active)
  VALUES (p_trainer_id, p_trainee_id, _caller, true)
  RETURNING id INTO _assignment_id;

  RETURN _assignment_id;
END;
$$;

-- Hardened concurrency-safe terminate_trainer_assignment
CREATE OR REPLACE FUNCTION public.terminate_trainer_assignment(
  p_trainee_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can terminate trainer assignments';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('trainee_assignment:' || p_trainee_id::text)::bigint);

  UPDATE public.trainer_assignments
  SET is_active = false
  WHERE trainee_id = p_trainee_id AND is_active = true;
END;
$$;


-- -----------------------------------------------------------------------------
-- 3. P0-3: Correct set_account_status RPC with Self-Deactivation Guard
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.set_account_status(
  p_profile_id UUID,
  p_enable BOOLEAN
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _target_role public.user_role;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  -- Require caller to be an active owner
  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can modify account status';
  END IF;

  -- Guard against owner self-deactivation
  IF p_profile_id = _caller AND p_enable = false THEN
    RAISE EXCEPTION 'Gym owner cannot deactivate their own account';
  END IF;

  -- Validate target profile exists
  SELECT role INTO _target_role FROM public.profiles WHERE id = p_profile_id;
  IF _target_role IS NULL THEN
    RAISE EXCEPTION 'Target profile % does not exist', p_profile_id;
  END IF;

  -- Prevent modifying status of other owners if multiple owners exist
  IF _target_role = 'owner' AND p_profile_id <> _caller THEN
    RAISE EXCEPTION 'Cannot modify status of another gym owner';
  END IF;

  UPDATE public.profiles
  SET is_active = p_enable, updated_at = now()
  WHERE id = p_profile_id;
END;
$$;


-- -----------------------------------------------------------------------------
-- 4. P0-5: Safe Public Trainer Directory View
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW public.trainer_directory AS
SELECT
  p.id,
  p.full_name,
  p.avatar_url,
  p.is_active,
  tp.specialization,
  tp.bio
FROM public.profiles p
LEFT JOIN public.trainer_profiles tp ON tp.id = p.id
WHERE p.role = 'trainer' AND p.is_active = true;

REVOKE ALL ON public.trainer_directory FROM PUBLIC;
GRANT SELECT ON public.trainer_directory TO authenticated;


-- -----------------------------------------------------------------------------
-- 5. P0-6: Group Chat Creation Hardening & Realtime Member Profile Projection
-- -----------------------------------------------------------------------------

-- 5.1 Safe conversation member profile projection (NO email, NO phone)
CREATE OR REPLACE VIEW public.conversation_member_profiles AS
SELECT
  cm.conversation_id,
  p.id,
  p.full_name,
  p.avatar_url,
  p.role
FROM public.conversation_members cm
JOIN public.profiles p ON p.id = cm.user_id
WHERE p.is_active = true;

REVOKE ALL ON public.conversation_member_profiles FROM PUBLIC;
GRANT SELECT ON public.conversation_member_profiles TO authenticated;

-- 5.2 Hardened create_group_conversation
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
  _caller UUID := auth.uid();
  _conv_id UUID;
  _valid_trainer_ids UUID[];
  _all_members UUID[];
  _cleaned_name TEXT;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  -- Only an active gym owner can create group conversations
  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can create group conversations';
  END IF;

  _cleaned_name := trim(COALESCE(p_name, ''));
  IF length(_cleaned_name) = 0 THEN
    RAISE EXCEPTION 'Group name cannot be empty';
  END IF;
  IF length(_cleaned_name) > 100 THEN
    RAISE EXCEPTION 'Group name cannot exceed 100 characters';
  END IF;

  -- Validate that member_ids contains only valid, active trainers
  SELECT ARRAY_AGG(DISTINCT p.id) INTO _valid_trainer_ids
  FROM public.profiles p
  WHERE p.id = ANY(p_member_ids)
    AND p.role = 'trainer'
    AND p.is_active = true;

  IF _valid_trainer_ids IS NULL OR array_length(_valid_trainer_ids, 1) < 1 THEN
    RAISE EXCEPTION 'At least one active trainer must be included in the group';
  END IF;

  -- Add the owner to the conversation
  _all_members := array_append(_valid_trainer_ids, _caller);

  -- Enforce maximum group membership limit (e.g. 50 members)
  IF array_length(_all_members, 1) > 50 THEN
    RAISE EXCEPTION 'Group membership exceeds maximum allowed limit of 50 members';
  END IF;

  -- Create conversation and members atomically
  INSERT INTO public.conversations (type, name, created_by)
  VALUES ('group', _cleaned_name, _caller)
  RETURNING id INTO _conv_id;

  INSERT INTO public.conversation_members (conversation_id, user_id)
  SELECT _conv_id, unnest(_all_members);

  RETURN _conv_id;
END;
$$;


-- -----------------------------------------------------------------------------
-- 6. P0-4: Comprehensive Inactive-User RLS Across All Tables and Storage
-- -----------------------------------------------------------------------------

-- 6.1 profiles
DROP POLICY IF EXISTS profiles_select ON public.profiles;
CREATE POLICY profiles_select ON public.profiles
  FOR SELECT
  USING (
    (auth.uid() = id)
    OR (
      public.is_active_user() AND (
        public.is_owner(auth.uid())
        OR (public.get_user_role(auth.uid()) = 'trainer' AND public.is_trainer_of(auth.uid(), id))
        OR (public.get_user_role(auth.uid()) = 'trainee' AND public.is_trainer_of(id, auth.uid()))
        OR EXISTS (
          SELECT 1
          FROM public.conversation_members cm1
          JOIN public.conversation_members cm2 ON cm1.conversation_id = cm2.conversation_id
          WHERE cm1.user_id = auth.uid() AND cm2.user_id = public.profiles.id
        )
      )
    )
  );

DROP POLICY IF EXISTS profiles_update_own ON public.profiles;
CREATE POLICY profiles_update_own ON public.profiles
  FOR UPDATE
  USING (auth.uid() = id AND public.is_active_user());

-- 6.2 trainer_profiles
DROP POLICY IF EXISTS trainer_profiles_select ON public.trainer_profiles;
CREATE POLICY trainer_profiles_select ON public.trainer_profiles
  FOR SELECT
  USING (public.is_active_user());

DROP POLICY IF EXISTS trainer_profiles_update_own ON public.trainer_profiles;
CREATE POLICY trainer_profiles_update_own ON public.trainer_profiles
  FOR UPDATE
  USING (auth.uid() = id AND public.is_active_user());

-- 6.3 trainee_profiles
DROP POLICY IF EXISTS trainee_profiles_select ON public.trainee_profiles;
CREATE POLICY trainee_profiles_select ON public.trainee_profiles
  FOR SELECT
  USING (
    public.is_active_user() AND (
      auth.uid() = id
      OR public.is_owner(auth.uid())
      OR public.is_trainer_of(auth.uid(), id)
    )
  );

DROP POLICY IF EXISTS trainee_profiles_update_own ON public.trainee_profiles;
CREATE POLICY trainee_profiles_update_own ON public.trainee_profiles
  FOR UPDATE
  USING (auth.uid() = id AND public.is_active_user());

DROP POLICY IF EXISTS trainee_profiles_update_trainer ON public.trainee_profiles;
CREATE POLICY trainee_profiles_update_trainer ON public.trainee_profiles
  FOR UPDATE
  USING (public.is_active_user() AND public.is_trainer_of(auth.uid(), id));

-- 6.4 trainer_assignments
DROP POLICY IF EXISTS trainer_assignments_trainer_select ON public.trainer_assignments;
CREATE POLICY trainer_assignments_trainer_select ON public.trainer_assignments
  FOR SELECT
  USING (auth.uid() = trainer_id AND public.is_active_user());

DROP POLICY IF EXISTS trainer_assignments_trainee_select ON public.trainer_assignments;
CREATE POLICY trainer_assignments_trainee_select ON public.trainer_assignments
  FOR SELECT
  USING (auth.uid() = trainee_id AND public.is_active_user());

-- 6.5 conversations & conversation_members
DROP POLICY IF EXISTS conversations_select ON public.conversations;
CREATE POLICY conversations_select ON public.conversations
  FOR SELECT
  USING (
    public.is_active_user() AND (
      public.is_owner(auth.uid())
      OR EXISTS (
        SELECT 1 FROM public.conversation_members cm
        WHERE cm.conversation_id = public.conversations.id AND cm.user_id = auth.uid()
      )
    )
  );

DROP POLICY IF EXISTS conversation_members_select ON public.conversation_members;
CREATE POLICY conversation_members_select ON public.conversation_members
  FOR SELECT
  USING (
    public.is_active_user() AND (
      public.is_owner(auth.uid())
      OR EXISTS (
        SELECT 1 FROM public.conversation_members cm
        WHERE cm.conversation_id = public.conversation_members.conversation_id AND cm.user_id = auth.uid()
      )
    )
  );

DROP POLICY IF EXISTS conversation_members_update ON public.conversation_members;
CREATE POLICY conversation_members_update ON public.conversation_members
  FOR UPDATE
  USING (auth.uid() = user_id AND public.is_active_user());

-- 6.6 messages
DROP POLICY IF EXISTS messages_select ON public.messages;
CREATE POLICY messages_select ON public.messages
  FOR SELECT
  USING (
    public.is_active_user() AND EXISTS (
      SELECT 1 FROM public.conversation_members cm
      WHERE cm.conversation_id = public.messages.conversation_id AND cm.user_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS messages_insert ON public.messages;
CREATE POLICY messages_insert ON public.messages
  FOR INSERT
  WITH CHECK (
    public.is_active_user() AND sender_id = auth.uid() AND EXISTS (
      SELECT 1 FROM public.conversation_members cm
      WHERE cm.conversation_id = public.messages.conversation_id AND cm.user_id = auth.uid()
    )
  );

-- 6.7 workout_plans
DROP POLICY IF EXISTS workout_plans_trainer_select ON public.workout_plans;
CREATE POLICY workout_plans_trainer_select ON public.workout_plans
  FOR SELECT
  USING (trainer_id = auth.uid() AND public.is_active_user());

DROP POLICY IF EXISTS workout_plans_trainee_select ON public.workout_plans;
CREATE POLICY workout_plans_trainee_select ON public.workout_plans
  FOR SELECT
  USING (trainee_id = auth.uid() AND public.is_active_user());

-- 6.8 progress_photos
DROP POLICY IF EXISTS progress_photos_trainer_select ON public.progress_photos;
CREATE POLICY progress_photos_trainer_select ON public.progress_photos
  FOR SELECT
  USING (
    public.is_active_user() AND public.is_trainer_of(auth.uid(), trainee_id)
  );

DROP POLICY IF EXISTS progress_photos_trainee_select ON public.progress_photos;
CREATE POLICY progress_photos_trainee_select ON public.progress_photos
  FOR SELECT
  USING (
    trainee_id = auth.uid() AND public.is_active_user()
  );

DROP POLICY IF EXISTS progress_photos_trainee_insert ON public.progress_photos;
CREATE POLICY progress_photos_trainee_insert ON public.progress_photos
  FOR INSERT
  WITH CHECK (
    trainee_id = auth.uid() AND public.is_active_user()
  );

-- 6.9 user_preferences
DROP POLICY IF EXISTS user_preferences_select ON public.user_preferences;
CREATE POLICY user_preferences_select ON public.user_preferences
  FOR SELECT
  USING (user_id = auth.uid() AND public.is_active_user());

DROP POLICY IF EXISTS user_preferences_update ON public.user_preferences;
CREATE POLICY user_preferences_update ON public.user_preferences
  FOR UPDATE
  USING (user_id = auth.uid() AND public.is_active_user());

-- 6.10 storage.objects (progress-photos bucket & avatars)
DROP POLICY IF EXISTS "Trainees can view their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can view their own progress photos"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND (storage.foldername(name))[1] = auth.uid()::text
  AND public.is_active_user()
);

DROP POLICY IF EXISTS "Trainees can upload their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can upload their own progress photos"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'progress-photos'
  AND (storage.foldername(name))[1] = auth.uid()::text
  AND public.is_active_user()
);

DROP POLICY IF EXISTS "Users can upload their own avatar" ON storage.objects;
CREATE POLICY "Users can upload their own avatar"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'avatars'
  AND (
    (storage.foldername(name))[1] = auth.uid()::text
    OR name LIKE (auth.uid()::text || '-%')
    OR name LIKE (auth.uid()::text || '.%')
  )
  AND public.is_active_user()
);


-- -----------------------------------------------------------------------------
-- 7. Grant Execution Permissions to Authenticated & Service Role
-- -----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.assign_trainer_to_trainee(UUID, UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.terminate_trainer_assignment(UUID) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.set_account_status(UUID, BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.create_group_conversation(TEXT, UUID[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.assign_trainer_to_trainee(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.terminate_trainer_assignment(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_account_status(UUID, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_group_conversation(TEXT, UUID[]) TO authenticated;

COMMIT;

