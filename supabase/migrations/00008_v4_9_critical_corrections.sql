-- Migration: 00008_v4_9_critical_corrections.sql
-- Description: GymGenie Version 4.9 Critical RLS Semantics, Storage Audit & View Replacement
-- Strictly forward-only; does not modify historical migrations.

BEGIN;

-- ============================================================================
-- 1. Safe View Replacement: conversation_member_profiles
-- Avoids DROP VIEW ... CASCADE. Replaces view safely preserving column contract.
-- ============================================================================

CREATE OR REPLACE VIEW public.conversation_member_profiles AS
SELECT
  cm.conversation_id,
  p.id,
  p.full_name,
  p.avatar_url,
  p.role,
  cm.joined_at
FROM public.conversation_members cm
JOIN public.profiles p ON p.id = cm.user_id
WHERE
  -- 1. Caller MUST be an active user (deactivated caller receives zero rows)
  public.is_active_user()
  -- 2. Target member profile MUST be active
  AND p.is_active = true
  -- 3. Scope: Owner can view members of any conversation, OR caller must be a member of this exact conversation
  AND (
    public.is_owner(auth.uid())
    OR EXISTS (
      SELECT 1
      FROM public.conversation_members cm_self
      WHERE cm_self.conversation_id = cm.conversation_id
        AND cm_self.user_id = auth.uid()
    )
  );

ALTER VIEW public.conversation_member_profiles OWNER TO postgres;

-- Explicit privilege enforcement
REVOKE ALL ON public.conversation_member_profiles FROM PUBLIC;
REVOKE ALL ON public.conversation_member_profiles FROM anon;
GRANT SELECT ON public.conversation_member_profiles TO authenticated;

-- ============================================================================
-- 2. Restrictive Safety Guards on Domain Tables (AS RESTRICTIVE)
-- Declares AS RESTRICTIVE policies. In PostgreSQL RLS, RESTRICTIVE policies
-- are combined with boolean AND with all PERMISSIVE policies, guaranteeing
-- that inactive users are DENIED even if an old permissive policy matches.
-- ============================================================================

-- profiles restrictive guard
DROP POLICY IF EXISTS "profiles_active_user_guard" ON public.profiles;
CREATE POLICY "profiles_active_user_guard" ON public.profiles
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- subscriptions restrictive guard
DROP POLICY IF EXISTS "subscriptions_active_user_guard" ON public.subscriptions;
CREATE POLICY "subscriptions_active_user_guard" ON public.subscriptions
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- subscription_history restrictive guard
DROP POLICY IF EXISTS "subscription_history_active_user_guard" ON public.subscription_history;
CREATE POLICY "subscription_history_active_user_guard" ON public.subscription_history
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- exercises restrictive guard
DROP POLICY IF EXISTS "exercises_active_user_guard" ON public.exercises;
CREATE POLICY "exercises_active_user_guard" ON public.exercises
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- foods restrictive guard
DROP POLICY IF EXISTS "foods_active_user_guard" ON public.foods;
CREATE POLICY "foods_active_user_guard" ON public.foods
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- conversations restrictive guard
DROP POLICY IF EXISTS "conversations_active_user_guard" ON public.conversations;
CREATE POLICY "conversations_active_user_guard" ON public.conversations
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- conversation_members restrictive guard
DROP POLICY IF EXISTS "conversation_members_active_user_guard" ON public.conversation_members;
CREATE POLICY "conversation_members_active_user_guard" ON public.conversation_members
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- messages restrictive guard
DROP POLICY IF EXISTS "messages_active_user_guard" ON public.messages;
CREATE POLICY "messages_active_user_guard" ON public.messages
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- progress_photos restrictive guard
DROP POLICY IF EXISTS "progress_photos_active_user_guard" ON public.progress_photos;
CREATE POLICY "progress_photos_active_user_guard" ON public.progress_photos
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- user_preferences restrictive guard
DROP POLICY IF EXISTS "user_preferences_active_user_guard" ON public.user_preferences;
CREATE POLICY "user_preferences_active_user_guard" ON public.user_preferences
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- notifications restrictive guard
DROP POLICY IF EXISTS "notifications_active_user_guard" ON public.notifications;
CREATE POLICY "notifications_active_user_guard" ON public.notifications
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- device_tokens restrictive guard
DROP POLICY IF EXISTS "device_tokens_active_user_guard" ON public.device_tokens;
CREATE POLICY "device_tokens_active_user_guard" ON public.device_tokens
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

-- ============================================================================
-- 3. Storage Policy Hardening: Explicit Path Protection on UPDATE
-- Enforces both USING and WITH CHECK on storage.objects UPDATE policies
-- ============================================================================

-- Update avatars UPDATE policy with both USING and WITH CHECK
DROP POLICY IF EXISTS "Users can update their own avatar" ON storage.objects;
CREATE POLICY "Users can update their own avatar"
ON storage.objects FOR UPDATE
TO authenticated
USING (
  bucket_id = 'avatars'
  AND public.is_active_user()
  AND (
    (storage.foldername(name))[1] = auth.uid()::text
    OR name LIKE (auth.uid()::text || '-%')
    OR name LIKE (auth.uid()::text || '.%')
  )
)
WITH CHECK (
  bucket_id = 'avatars'
  AND public.is_active_user()
  AND (
    (storage.foldername(name))[1] = auth.uid()::text
    OR name LIKE (auth.uid()::text || '-%')
    OR name LIKE (auth.uid()::text || '.%')
  )
);

-- Update progress-photos UPDATE policy with both USING and WITH CHECK
DROP POLICY IF EXISTS "Trainees can update their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can update their own progress photos"
ON storage.objects FOR UPDATE
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND public.is_active_user()
  AND NOT public.is_owner(auth.uid())
  AND (storage.foldername(name))[1] = auth.uid()::text
)
WITH CHECK (
  bucket_id = 'progress-photos'
  AND public.is_active_user()
  AND NOT public.is_owner(auth.uid())
  AND (storage.foldername(name))[1] = auth.uid()::text
);

COMMIT;

