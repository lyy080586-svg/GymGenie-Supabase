-- Migration: 00007_v4_8_security_hardening.sql
-- Description: GymGenie Version 4.8 Security Gap Closure & Hardening
-- Strictly forward-only; does not modify historical migrations.

BEGIN;

-- ============================================================================
-- 1. Secure conversation_member_profiles View for Inactive Callers
-- Ensures that callers with deactivated accounts (even with still-valid JWTs)
-- receive exactly zero rows.
-- ============================================================================

DROP VIEW IF EXISTS public.conversation_member_profiles CASCADE;

CREATE VIEW public.conversation_member_profiles AS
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
  -- 2. Member profile MUST be active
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

-- Revoke all privileges from PUBLIC and anon; grant SELECT strictly to authenticated
REVOKE ALL ON public.conversation_member_profiles FROM PUBLIC;
REVOKE ALL ON public.conversation_member_profiles FROM anon;
GRANT SELECT ON public.conversation_member_profiles TO authenticated;

-- ============================================================================
-- 2. Storage Policies: Enforce is_active_user on storage.objects
-- Prevents deactivated accounts from uploading, updating, or viewing files.
-- ============================================================================

-- 'avatars' bucket policies
DROP POLICY IF EXISTS "Users can upload their own avatar" ON storage.objects;
CREATE POLICY "Users can upload their own avatar"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'avatars'
  AND public.is_active_user()
  AND (
    (storage.foldername(name))[1] = auth.uid()::text
    OR name LIKE (auth.uid()::text || '-%')
    OR name LIKE (auth.uid()::text || '.%')
  )
);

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
);

DROP POLICY IF EXISTS "Users can delete their own avatar" ON storage.objects;
CREATE POLICY "Users can delete their own avatar"
ON storage.objects FOR DELETE
TO authenticated
USING (
  bucket_id = 'avatars'
  AND public.is_active_user()
  AND (
    (storage.foldername(name))[1] = auth.uid()::text
    OR name LIKE (auth.uid()::text || '-%')
    OR name LIKE (auth.uid()::text || '.%')
  )
);

-- 'progress-photos' bucket policies
DROP POLICY IF EXISTS "Assigned trainers can view trainee progress photos" ON storage.objects;
CREATE POLICY "Assigned trainers can view trainee progress photos"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND public.is_active_user()
  AND NOT public.is_owner(auth.uid())
  AND (
    CASE
      WHEN (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      THEN public.is_trainer_of(auth.uid(), ((storage.foldername(name))[1])::UUID)
      ELSE false
    END
  )
);

DROP POLICY IF EXISTS "Trainees can view their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can view their own progress photos"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND public.is_active_user()
  AND NOT public.is_owner(auth.uid())
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Trainees can upload their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can upload their own progress photos"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'progress-photos'
  AND public.is_active_user()
  AND NOT public.is_owner(auth.uid())
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Trainees can update their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can update their own progress photos"
ON storage.objects FOR UPDATE
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND public.is_active_user()
  AND NOT public.is_owner(auth.uid())
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Trainees can delete their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can delete their own progress photos"
ON storage.objects FOR DELETE
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND public.is_active_user()
  AND NOT public.is_owner(auth.uid())
  AND (storage.foldername(name))[1] = auth.uid()::text
);

-- ============================================================================
-- 3. Inactive Caller Enforcement on progress_photos Table
-- ============================================================================

DROP POLICY IF EXISTS progress_photos_trainer_select ON public.progress_photos;
CREATE POLICY progress_photos_trainer_select ON public.progress_photos
  FOR SELECT TO authenticated
  USING (
    public.is_active_user()
    AND NOT public.is_owner(auth.uid())
    AND public.is_trainer_of(auth.uid(), trainee_id)
  );

DROP POLICY IF EXISTS progress_photos_trainee_select ON public.progress_photos;
CREATE POLICY progress_photos_trainee_select ON public.progress_photos
  FOR SELECT TO authenticated
  USING (
    public.is_active_user()
    AND NOT public.is_owner(auth.uid())
    AND trainee_id = auth.uid()
  );

DROP POLICY IF EXISTS progress_photos_trainee_insert ON public.progress_photos;
CREATE POLICY progress_photos_trainee_insert ON public.progress_photos
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_active_user()
    AND NOT public.is_owner(auth.uid())
    AND trainee_id = auth.uid()
  );

DROP POLICY IF EXISTS progress_photos_trainee_update ON public.progress_photos;
CREATE POLICY progress_photos_trainee_update ON public.progress_photos
  FOR UPDATE TO authenticated
  USING (
    public.is_active_user()
    AND NOT public.is_owner(auth.uid())
    AND trainee_id = auth.uid()
  )
  WITH CHECK (
    public.is_active_user()
    AND NOT public.is_owner(auth.uid())
    AND trainee_id = auth.uid()
  );

DROP POLICY IF EXISTS progress_photos_trainee_delete ON public.progress_photos;
CREATE POLICY progress_photos_trainee_delete ON public.progress_photos
  FOR DELETE TO authenticated
  USING (
    public.is_active_user()
    AND NOT public.is_owner(auth.uid())
    AND trainee_id = auth.uid()
  );

-- ============================================================================
-- 4. Inactive Caller Enforcement on user_preferences Table
-- ============================================================================

DROP POLICY IF EXISTS user_preferences_select ON public.user_preferences;
CREATE POLICY user_preferences_select ON public.user_preferences
  FOR SELECT TO authenticated
  USING (
    public.is_active_user()
    AND user_id = auth.uid()
  );

DROP POLICY IF EXISTS user_preferences_insert ON public.user_preferences;
CREATE POLICY user_preferences_insert ON public.user_preferences
  FOR INSERT TO authenticated
  WITH CHECK (
    public.is_active_user()
    AND user_id = auth.uid()
  );

DROP POLICY IF EXISTS user_preferences_update ON public.user_preferences;
CREATE POLICY user_preferences_update ON public.user_preferences
  FOR UPDATE TO authenticated
  USING (
    public.is_active_user()
    AND user_id = auth.uid()
  )
  WITH CHECK (
    public.is_active_user()
    AND user_id = auth.uid()
  );

COMMIT;

