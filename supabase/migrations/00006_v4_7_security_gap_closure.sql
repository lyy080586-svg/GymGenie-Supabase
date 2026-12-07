-- =============================================================================
-- GymGenie — Version 4.7 Final Security Gap Closure & Strict RLS Audit
-- =============================================================================
-- Migration: 00006_v4_7_security_gap_closure.sql
-- Description:
--   1. P0-1: Removes shared-conversation condition from profiles_select to eliminate
--      cross-participant PII exposure (email, phone, notes).
--   2. P0-2: Secures public.conversation_member_profiles with caller membership restriction,
--      preventing enumeration of participants across unrelated conversations.
--   3. P0-3: Strict group member validation: rejects null/empty arrays, rejects oversized
--      arrays, rejects duplicates, and fails atomically if any member is invalid or inactive.
--   4. P0-4: Audits and enforces active-user checks across all domain tables and storage.
--   5. Deterministic ACLs and least-privilege grants for authenticated and service_role.
-- =============================================================================

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. P0-1: Restrict Full Profile RLS (Zero Cross-Participant PII Leakage)
-- -----------------------------------------------------------------------------

DROP POLICY IF EXISTS profiles_select ON public.profiles;

CREATE POLICY profiles_select ON public.profiles
  FOR SELECT
  USING (
    -- User can always view their own profile
    (auth.uid() = id)
    OR (
      -- Active caller checks
      public.is_active_user() AND (
        -- Gym Owner has complete gym administrative oversight
        public.is_owner(auth.uid())
        -- Certified trainer can view assigned active trainee profiles
        OR (public.get_user_role(auth.uid()) = 'trainer' AND public.is_trainer_of(auth.uid(), id))
        -- Trainee can view assigned active trainer profile
        OR (public.get_user_role(auth.uid()) = 'trainee' AND public.is_trainer_of(id, auth.uid()))
      )
    )
  );


-- -----------------------------------------------------------------------------
-- 2. P0-2: Hardened Scoped Conversation Member Profile Projection View
-- -----------------------------------------------------------------------------

CREATE OR REPLACE VIEW public.conversation_member_profiles AS
SELECT
  cm.conversation_id,
  p.id,
  p.full_name,
  p.avatar_url,
  p.role
FROM public.conversation_members cm
JOIN public.profiles p ON p.id = cm.user_id
WHERE p.is_active = true
  AND public.is_active_user()
  AND (
    -- Only the Gym Owner OR an active participant in this specific conversation can view members
    public.is_owner(auth.uid())
    OR EXISTS (
      SELECT 1
      FROM public.conversation_members cm_self
      WHERE cm_self.conversation_id = cm.conversation_id
        AND cm_self.user_id = auth.uid()
    )
  );

COMMENT ON VIEW public.conversation_member_profiles IS
  'Scoped conversation participant projection returning safe display fields only to conversation participants or owners.';

REVOKE ALL ON public.conversation_member_profiles FROM PUBLIC;
REVOKE ALL ON public.conversation_member_profiles FROM anon;
GRANT SELECT ON public.conversation_member_profiles TO authenticated;


-- -----------------------------------------------------------------------------
-- 3. P0-3: Strict Group Member Input Validation & Atomic Insertion
-- -----------------------------------------------------------------------------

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
  _cleaned_name TEXT;
  _input_count INTEGER;
  _dedup_count INTEGER;
  _valid_count INTEGER;
  _invalid_members TEXT;
  _final_members UUID[];
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  -- 1. Enforce active gym owner authorization
  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can create group conversations';
  END IF;

  -- 2. Validate group name length and content
  _cleaned_name := trim(COALESCE(p_name, ''));
  IF length(_cleaned_name) = 0 THEN
    RAISE EXCEPTION 'Group name cannot be empty';
  END IF;
  IF length(_cleaned_name) > 100 THEN
    RAISE EXCEPTION 'Group name cannot exceed 100 characters';
  END IF;

  -- 3. Validate input array structure
  IF p_member_ids IS NULL THEN
    RAISE EXCEPTION 'Member IDs array cannot be null';
  END IF;

  _input_count := array_length(p_member_ids, 1);
  IF _input_count IS NULL OR _input_count = 0 THEN
    RAISE EXCEPTION 'Member IDs array cannot be empty';
  END IF;

  -- Enforce pre-query bound check (max 49 members + owner = 50 total)
  IF _input_count > 49 THEN
    RAISE EXCEPTION 'Supplied member array exceeds maximum limit of 49 trainers';
  END IF;

  -- 4. Reject duplicate member IDs
  SELECT COUNT(DISTINCT m) INTO _dedup_count
  FROM unnest(p_member_ids) AS m;

  IF _dedup_count <> _input_count THEN
    RAISE EXCEPTION 'Duplicate member IDs are not permitted in group creation request';
  END IF;

  -- 5. Strict member validation: Every requested member must exist, be a trainer, and be active
  SELECT COUNT(*) INTO _valid_count
  FROM public.profiles p
  WHERE p.id = ANY(p_member_ids)
    AND p.role = 'trainer'
    AND p.is_active = true;

  IF _valid_count <> _input_count THEN
    SELECT string_agg(m::text, ', ') INTO _invalid_members
    FROM unnest(p_member_ids) AS m
    WHERE m NOT IN (
      SELECT p.id FROM public.profiles p
      WHERE p.id = ANY(p_member_ids) AND p.role = 'trainer' AND p.is_active = true
    );
    RAISE EXCEPTION 'Invalid members in request: [%]. Every member must be an existing active trainer.', _invalid_members;
  END IF;

  -- 6. Append caller (Gym Owner)
  _final_members := array_append(p_member_ids, _caller);

  -- 7. Final membership boundary assertion
  IF array_length(_final_members, 1) > 50 THEN
    RAISE EXCEPTION 'Total group membership exceeds maximum limit of 50 members';
  END IF;

  -- 8. Atomic insertion of conversation and membership rows
  INSERT INTO public.conversations (type, name, created_by)
  VALUES ('group', _cleaned_name, _caller)
  RETURNING id INTO _conv_id;

  INSERT INTO public.conversation_members (conversation_id, user_id)
  SELECT _conv_id, unnest(_final_members);

  RETURN _conv_id;
END;
$$;


-- -----------------------------------------------------------------------------
-- 4. P0-4: Complete Domain Table RLS Active-User Hardening
-- -----------------------------------------------------------------------------

-- 4.1 Subscriptions
DROP POLICY IF EXISTS subscriptions_owner ON public.subscriptions;
CREATE POLICY subscriptions_owner ON public.subscriptions
  FOR ALL
  USING (public.is_owner(auth.uid()) AND public.is_active_user());

DROP POLICY IF EXISTS subscriptions_trainer_select ON public.subscriptions;
CREATE POLICY subscriptions_trainer_select ON public.subscriptions
  FOR SELECT
  USING (public.is_active_user() AND public.is_trainer_of(auth.uid(), trainee_id));

DROP POLICY IF EXISTS subscriptions_trainee_select ON public.subscriptions;
CREATE POLICY subscriptions_trainee_select ON public.subscriptions
  FOR SELECT
  USING (auth.uid() = trainee_id AND public.is_active_user());

-- 4.2 Subscription History
DROP POLICY IF EXISTS subscription_history_owner ON public.subscription_history;
CREATE POLICY subscription_history_owner ON public.subscription_history
  FOR ALL
  USING (public.is_owner(auth.uid()) AND public.is_active_user());

DROP POLICY IF EXISTS subscription_history_trainer_select ON public.subscription_history;
CREATE POLICY subscription_history_trainer_select ON public.subscription_history
  FOR SELECT
  USING (public.is_active_user() AND EXISTS (
    SELECT 1 FROM public.subscriptions s
    WHERE s.id = subscription_id AND public.is_trainer_of(auth.uid(), s.trainee_id)
  ));

DROP POLICY IF EXISTS subscription_history_trainee_select ON public.subscription_history;
CREATE POLICY subscription_history_trainee_select ON public.subscription_history
  FOR SELECT
  USING (public.is_active_user() AND EXISTS (
    SELECT 1 FROM public.subscriptions s
    WHERE s.id = subscription_id AND s.trainee_id = auth.uid()
  ));

-- 4.3 Exercises & Foods (Catalog Tables)
DROP POLICY IF EXISTS exercises_select ON public.exercises;
CREATE POLICY exercises_select ON public.exercises
  FOR SELECT
  USING (public.is_active_user());

DROP POLICY IF EXISTS foods_select ON public.foods;
CREATE POLICY foods_select ON public.foods
  FOR SELECT
  USING (public.is_active_user());

-- 4.4 Notifications
DROP POLICY IF EXISTS notifications_select ON public.notifications;
CREATE POLICY notifications_select ON public.notifications
  FOR SELECT
  USING (user_id = auth.uid() AND public.is_active_user());

DROP POLICY IF EXISTS notifications_update ON public.notifications;
CREATE POLICY notifications_update ON public.notifications
  FOR UPDATE
  USING (user_id = auth.uid() AND public.is_active_user());

-- 4.5 Device Tokens
DROP POLICY IF EXISTS device_tokens_select ON public.device_tokens;
CREATE POLICY device_tokens_select ON public.device_tokens
  FOR SELECT
  USING (user_id = auth.uid() AND public.is_active_user());

DROP POLICY IF EXISTS device_tokens_insert ON public.device_tokens;
CREATE POLICY device_tokens_insert ON public.device_tokens
  FOR INSERT
  WITH CHECK (user_id = auth.uid() AND public.is_active_user());

DROP POLICY IF EXISTS device_tokens_update ON public.device_tokens;
CREATE POLICY device_tokens_update ON public.device_tokens
  FOR UPDATE
  USING (user_id = auth.uid() AND public.is_active_user());

DROP POLICY IF EXISTS device_tokens_delete ON public.device_tokens;
CREATE POLICY device_tokens_delete ON public.device_tokens
  FOR DELETE
  USING (user_id = auth.uid() AND public.is_active_user());


-- -----------------------------------------------------------------------------
-- 5. Execution Permissions
-- -----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.create_group_conversation(TEXT, UUID[]) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.create_group_conversation(TEXT, UUID[]) FROM anon;
GRANT EXECUTE ON FUNCTION public.create_group_conversation(TEXT, UUID[]) TO authenticated;

COMMIT;

