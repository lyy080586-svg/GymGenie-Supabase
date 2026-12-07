-- =============================================================================
-- GymGenie — Version 4.5 Security Hardening & Concurrency Controls
-- =============================================================================
-- Migration: 00004_secure_profiles_and_grants.sql
-- Description:
--   1. Deterministic column-level and table-level ACL revocations & grants
--   2. Non-recursive SECURITY DEFINER helper public.is_active_user()
--   3. Anti-probing hardening for get_user_role, is_owner, and is_trainer_of
--   4. profiles_select RLS policy overhaul (PII protection, no user enumeration)
--   5. public.trainer_directory safe view for directory browsing
--   6. Canonical direct_user_pair column, backfill, and partial unique index
--   7. Atomic, concurrency-safe RPC create_direct_conversation()
--   8. Atomic RPC create_group_conversation()
--   9. Concurrency-safe trainer assignment & termination RPCs with advisory locking
--  10. Account activation/deactivation RPC set_account_status()
-- =============================================================================

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Table & Column Privileges: Deterministic Least-Privilege Setup
-- -----------------------------------------------------------------------------

-- Revoke all table-level and column-level privileges from authenticated & public
REVOKE ALL ON TABLE public.conversation_members FROM authenticated;
REVOKE ALL ON TABLE public.conversation_members FROM PUBLIC;

REVOKE ALL ON TABLE public.messages FROM authenticated;
REVOKE ALL ON TABLE public.messages FROM PUBLIC;

REVOKE ALL ON TABLE public.conversations FROM authenticated;
REVOKE ALL ON TABLE public.conversations FROM PUBLIC;

REVOKE ALL ON TABLE public.user_preferences FROM authenticated;
REVOKE ALL ON TABLE public.user_preferences FROM PUBLIC;

REVOKE ALL ON TABLE public.trainer_assignments FROM authenticated;
REVOKE ALL ON TABLE public.trainer_assignments FROM PUBLIC;

-- Re-grant strict least-privilege permissions to authenticated
-- conversations: SELECT, INSERT, UPDATE (no DELETE)
GRANT SELECT, INSERT, UPDATE ON TABLE public.conversations TO authenticated;

-- messages: SELECT, INSERT (no UPDATE, no DELETE)
GRANT SELECT, INSERT ON TABLE public.messages TO authenticated;

-- user_preferences: SELECT, INSERT, UPDATE (no DELETE)
GRANT SELECT, INSERT, UPDATE ON TABLE public.user_preferences TO authenticated;

-- conversation_members: SELECT, INSERT, DELETE
GRANT SELECT, INSERT, DELETE ON TABLE public.conversation_members TO authenticated;
-- Allow UPDATE ONLY on last_read_at
GRANT UPDATE (last_read_at) ON TABLE public.conversation_members TO authenticated;

-- trainer_assignments: Read-only for authenticated (mutations performed via RPC or owner)
GRANT SELECT ON TABLE public.trainer_assignments TO authenticated;


-- -----------------------------------------------------------------------------
-- 2. Non-recursive SECURITY DEFINER Active-User Helper
-- -----------------------------------------------------------------------------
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

COMMENT ON FUNCTION public.is_active_user(UUID) IS
  'Securely checks if a user is active without triggering recursive RLS evaluation on profiles.';


-- -----------------------------------------------------------------------------
-- 3. Anti-Probing Hardened Authorization Functions
-- -----------------------------------------------------------------------------

-- 3.1 get_user_role: Callers may only inspect their own role, unless caller is owner
CREATE OR REPLACE FUNCTION public.get_user_role(user_id UUID)
RETURNS user_role
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
  _role user_role;
BEGIN
  IF _caller IS NULL THEN
    RETURN NULL;
  END IF;

  -- Caller can only inspect their own role, unless owner
  IF _caller <> user_id THEN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = _caller AND role = 'owner') THEN
      RAISE EXCEPTION 'unauthorized role query';
    END IF;
  END IF;

  SELECT role INTO _role FROM public.profiles WHERE id = user_id;
  RETURN _role;
END;
$$;

-- 3.2 is_owner: Callers may only check their own status, unless caller is owner
CREATE OR REPLACE FUNCTION public.is_owner(user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
BEGIN
  IF _caller IS NULL THEN
    RETURN false;
  END IF;

  -- Anti-probing: return false rather than leaking owner identity to non-owners
  IF _caller <> user_id THEN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = _caller AND role = 'owner') THEN
      RETURN false;
    END IF;
  END IF;

  RETURN EXISTS (SELECT 1 FROM public.profiles WHERE id = user_id AND role = 'owner');
END;
$$;

-- 3.3 is_trainer_of: Caller must be the trainer, the trainee, or the owner
CREATE OR REPLACE FUNCTION public.is_trainer_of(p_trainer_id UUID, p_trainee_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
BEGIN
  IF _caller IS NULL THEN
    RETURN false;
  END IF;

  IF _caller <> p_trainer_id AND _caller <> p_trainee_id THEN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = _caller AND role = 'owner') THEN
      RETURN false;
    END IF;
  END IF;

  RETURN EXISTS (
    SELECT 1
    FROM public.trainer_assignments
    WHERE trainer_id = p_trainer_id
      AND trainee_id = p_trainee_id
      AND is_active  = true
  );
END;
$$;


-- -----------------------------------------------------------------------------
-- 4. Overhaul profiles_select RLS (Eliminate PII Leaks & Recursive Evaluation)
-- -----------------------------------------------------------------------------
DROP POLICY IF EXISTS profiles_select ON public.profiles;

CREATE POLICY profiles_select ON public.profiles
  FOR SELECT
  USING (
    -- User can always view their own profile
    (auth.uid() = id)
    OR (
      -- Caller must be active
      public.is_active_user() AND (
        -- Gym Owner has full visibility over all gym members
        public.is_owner(auth.uid())
        -- Trainer can view assigned active trainees
        OR (public.get_user_role(auth.uid()) = 'trainer' AND public.is_trainer_of(auth.uid(), id))
        -- Trainee can view assigned active trainer
        OR (public.get_user_role(auth.uid()) = 'trainee' AND public.is_trainer_of(id, auth.uid()))
        -- Participants sharing an active conversation can view member profiles
        OR EXISTS (
          SELECT 1
          FROM public.conversation_members cm1
          JOIN public.conversation_members cm2 ON cm1.conversation_id = cm2.conversation_id
          WHERE cm1.user_id = auth.uid() AND cm2.user_id = public.profiles.id
        )
      )
    )
  );


-- -----------------------------------------------------------------------------
-- 5. Safe Trainer Directory View (Redacts PII: email, phone, medical notes)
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

GRANT SELECT ON public.trainer_directory TO authenticated;


-- -----------------------------------------------------------------------------
-- 6. Direct Conversation Uniqueness & Historical Backfill
-- -----------------------------------------------------------------------------
ALTER TABLE public.conversations ADD COLUMN IF NOT EXISTS direct_user_pair TEXT;

DO $$
DECLARE
  r RECORD;
  v_count INTEGER;
  v_pair TEXT;
BEGIN
  FOR r IN SELECT id FROM public.conversations WHERE type = 'direct'
  LOOP
    SELECT COUNT(*) INTO v_count
    FROM public.conversation_members
    WHERE conversation_id = r.id;

    IF v_count = 2 THEN
      SELECT concat_ws(':', LEAST(m1.user_id::text, m2.user_id::text), GREATEST(m1.user_id::text, m2.user_id::text))
      INTO v_pair
      FROM public.conversation_members m1
      JOIN public.conversation_members m2 ON m1.conversation_id = r.id AND m2.conversation_id = r.id
      WHERE m1.user_id <> m2.user_id
      LIMIT 1;

      UPDATE public.conversations
      SET direct_user_pair = v_pair
      WHERE id = r.id;
    ELSE
      RAISE NOTICE 'Direct conversation % has % members (expected 2); excluded from direct_user_pair backfill.', r.id, v_count;
    END IF;
  END LOOP;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS ux_conversations_direct_user_pair
  ON public.conversations (direct_user_pair)
  WHERE type = 'direct' AND direct_user_pair IS NOT NULL;


-- -----------------------------------------------------------------------------
-- 7. Atomic Concurrency-Safe Conversation Creation RPCs
-- -----------------------------------------------------------------------------

-- 7.1 create_direct_conversation
CREATE OR REPLACE FUNCTION public.create_direct_conversation(
  p_user_a UUID,
  p_user_b UUID
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
  _pair TEXT;
  _conv_id UUID;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF p_user_a = p_user_b THEN
    RAISE EXCEPTION 'Cannot create direct conversation with self';
  END IF;

  IF _caller <> p_user_a AND _caller <> p_user_b THEN
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = _caller AND role = 'owner') THEN
      RAISE EXCEPTION 'Caller must be a participant in the conversation';
    END IF;
  END IF;

  _pair := concat_ws(':', LEAST(p_user_a::text, p_user_b::text), GREATEST(p_user_a::text, p_user_b::text));

  -- Concurrency serialization lock on pair hash
  PERFORM pg_advisory_xact_lock(hashtext('direct_conv:' || _pair)::bigint);

  -- Check existing direct conversation
  SELECT id INTO _conv_id
  FROM public.conversations
  WHERE direct_user_pair = _pair
  LIMIT 1;

  IF _conv_id IS NOT NULL THEN
    RETURN _conv_id;
  END IF;

  -- Create conversation & add members atomically
  INSERT INTO public.conversations (type, direct_user_pair, created_by)
  VALUES ('direct', _pair, _caller)
  RETURNING id INTO _conv_id;

  INSERT INTO public.conversation_members (conversation_id, user_id)
  VALUES (_conv_id, p_user_a), (_conv_id, p_user_b)
  ON CONFLICT (conversation_id, user_id) DO NOTHING;

  RETURN _conv_id;
END;
$$;

-- 7.2 create_group_conversation
CREATE OR REPLACE FUNCTION public.create_group_conversation(
  p_name TEXT,
  p_member_ids UUID[]
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
  _conv_id UUID;
  _distinct_members UUID[];
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF p_name IS NULL OR length(trim(p_name)) = 0 THEN
    RAISE EXCEPTION 'Group name cannot be empty';
  END IF;

  SELECT ARRAY_AGG(DISTINCT m) INTO _distinct_members
  FROM unnest(array_append(p_member_ids, _caller)) AS m;

  IF array_length(_distinct_members, 1) < 2 THEN
    RAISE EXCEPTION 'Group conversation must have at least two distinct members';
  END IF;

  INSERT INTO public.conversations (type, name, created_by)
  VALUES ('group', trim(p_name), _caller)
  RETURNING id INTO _conv_id;

  INSERT INTO public.conversation_members (conversation_id, user_id)
  SELECT _conv_id, unnest(_distinct_members);

  RETURN _conv_id;
END;
$$;


-- -----------------------------------------------------------------------------
-- 8. Concurrency-Safe Trainer Assignment & Termination RPCs
-- -----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.assign_trainer_to_trainee(
  p_trainer_id UUID,
  p_trainee_id UUID
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
  _assignment_id UUID;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = _caller AND role = 'owner') THEN
    RAISE EXCEPTION 'Only the gym owner can assign trainers';
  END IF;

  -- Advisory lock per trainee to prevent concurrent conflicting assignments
  PERFORM pg_advisory_xact_lock(hashtext('trainee_assignment:' || p_trainee_id::text)::bigint);

  -- Deactivate previous active assignment
  UPDATE public.trainer_assignments
  SET is_active = false
  WHERE trainee_id = p_trainee_id AND is_active = true;

  -- Create new assignment
  INSERT INTO public.trainer_assignments (trainer_id, trainee_id, assigned_by, is_active)
  VALUES (p_trainer_id, p_trainee_id, _caller, true)
  RETURNING id INTO _assignment_id;

  RETURN _assignment_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.terminate_trainer_assignment(
  p_trainee_id UUID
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
    RAISE EXCEPTION 'Only the gym owner can terminate trainer assignments';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('trainee_assignment:' || p_trainee_id::text)::bigint);

  UPDATE public.trainer_assignments
  SET is_active = false
  WHERE trainee_id = p_trainee_id AND is_active = true;
END;
$$;


-- -----------------------------------------------------------------------------
-- 9. Account Activation / Deactivation RPC
-- -----------------------------------------------------------------------------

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


-- -----------------------------------------------------------------------------
-- 10. Grant Execution Rights to Authenticated Role
-- -----------------------------------------------------------------------------
GRANT EXECUTE ON FUNCTION public.is_active_user(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_user_role(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_owner(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_trainer_of(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_direct_conversation(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_group_conversation(TEXT, UUID[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.assign_trainer_to_trainee(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.terminate_trainer_assignment(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_account_status(UUID, BOOLEAN) TO authenticated;

COMMIT;

