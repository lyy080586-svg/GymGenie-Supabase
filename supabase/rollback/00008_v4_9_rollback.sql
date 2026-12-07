-- =============================================================================
-- Migration: 00008_v4_9_rollback.sql
-- Classification: SAFE ROLLBACK SCRIPT (Database Only)
-- =============================================================================
-- Purpose:
-- Reverts Version 4.9 restrictive guard policies while GUARANTEEING:
-- 1. Inactive-caller guard on `conversation_member_profiles` view is PRESERVED.
-- 2. Co-participant PII protection on `public.profiles` is PRESERVED.
-- 3. Storage UPDATE path validations (USING and WITH CHECK) are PRESERVED.
-- 4. PUBLIC and anon privileges remain revoked.
--
-- Security Profile:
-- After this rollback, inactive user enforcement falls back to the individual
-- table-level permissive policies (from migrations 00006 and 00007).
-- Does NOT re-introduce any known P0 vulnerability.
-- =============================================================================

BEGIN;

-- 1. Drop the explicit RESTRICTIVE active user guards
DROP POLICY IF EXISTS "profiles_active_user_guard" ON public.profiles;
DROP POLICY IF EXISTS "subscriptions_active_user_guard" ON public.subscriptions;
DROP POLICY IF EXISTS "subscription_history_active_user_guard" ON public.subscription_history;
DROP POLICY IF EXISTS "exercises_active_user_guard" ON public.exercises;
DROP POLICY IF EXISTS "foods_active_user_guard" ON public.foods;
DROP POLICY IF EXISTS "conversations_active_user_guard" ON public.conversations;
DROP POLICY IF EXISTS "conversation_members_active_user_guard" ON public.conversation_members;
DROP POLICY IF EXISTS "messages_active_user_guard" ON public.messages;
DROP POLICY IF EXISTS "progress_photos_active_user_guard" ON public.progress_photos;
DROP POLICY IF EXISTS "user_preferences_active_user_guard" ON public.user_preferences;
DROP POLICY IF EXISTS "notifications_active_user_guard" ON public.notifications;
DROP POLICY IF EXISTS "device_tokens_active_user_guard" ON public.device_tokens;

-- 2. Ensure conversation_member_profiles view retains inactive caller protection
-- (Uses CREATE OR REPLACE to avoid dropping dependent objects)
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
  public.is_active_user()
  AND p.is_active = true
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

REVOKE ALL ON public.conversation_member_profiles FROM PUBLIC;
REVOKE ALL ON public.conversation_member_profiles FROM anon;
GRANT SELECT ON public.conversation_member_profiles TO authenticated;

COMMIT;

