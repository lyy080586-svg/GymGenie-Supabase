-- =============================================================================
-- Migration: 00007_v4_8_rollback_safe.sql
-- Classification: CONDITIONAL ROLLBACK SCRIPT (Database Only)
-- =============================================================================
-- Purpose:
-- Reverts Version 4.8 migration delta while preserving core security invariants:
-- 1. Does NOT revert `profiles_select` to the vulnerable shared-conversation branch.
-- 2. Preserves inactive-caller protection on `conversation_member_profiles`.
-- 3. Avoids blind `DROP ... CASCADE` that could drop dependent objects.
-- 4. Explicitly revokes all privileges from PUBLIC and anon before granting.
-- =============================================================================

BEGIN;

-- 1. Preserve conversation_member_profiles view with active caller check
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

-- 2. Revert storage.objects policies to Version 4.7 baseline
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
);

DROP POLICY IF EXISTS "Users can update their own avatar" ON storage.objects;
CREATE POLICY "Users can update their own avatar"
ON storage.objects FOR UPDATE
TO authenticated
USING (
  bucket_id = 'avatars'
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
  AND (
    (storage.foldername(name))[1] = auth.uid()::text
    OR name LIKE (auth.uid()::text || '-%')
    OR name LIKE (auth.uid()::text || '.%')
  )
);

DROP POLICY IF EXISTS "Assigned trainers can view trainee progress photos" ON storage.objects;
CREATE POLICY "Assigned trainers can view trainee progress photos"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'progress-photos'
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
  AND NOT public.is_owner(auth.uid())
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Trainees can upload their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can upload their own progress photos"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'progress-photos'
  AND NOT public.is_owner(auth.uid())
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Trainees can update their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can update their own progress photos"
ON storage.objects FOR UPDATE
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND NOT public.is_owner(auth.uid())
  AND (storage.foldername(name))[1] = auth.uid()::text
);

DROP POLICY IF EXISTS "Trainees can delete their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can delete their own progress photos"
ON storage.objects FOR DELETE
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND NOT public.is_owner(auth.uid())
  AND (storage.foldername(name))[1] = auth.uid()::text
);

-- 3. Revert progress_photos and user_preferences table policies
DROP POLICY IF EXISTS progress_photos_trainer_select ON public.progress_photos;
CREATE POLICY progress_photos_trainer_select ON public.progress_photos
  FOR SELECT TO authenticated
  USING (
    NOT public.is_owner(auth.uid())
    AND public.is_trainer_of(auth.uid(), trainee_id)
  );

DROP POLICY IF EXISTS progress_photos_trainee_select ON public.progress_photos;
CREATE POLICY progress_photos_trainee_select ON public.progress_photos
  FOR SELECT TO authenticated
  USING (
    NOT public.is_owner(auth.uid())
    AND trainee_id = auth.uid()
  );

DROP POLICY IF EXISTS progress_photos_trainee_insert ON public.progress_photos;
CREATE POLICY progress_photos_trainee_insert ON public.progress_photos
  FOR INSERT TO authenticated
  WITH CHECK (
    NOT public.is_owner(auth.uid())
    AND trainee_id = auth.uid()
  );

DROP POLICY IF EXISTS progress_photos_trainee_update ON public.progress_photos;
CREATE POLICY progress_photos_trainee_update ON public.progress_photos
  FOR UPDATE TO authenticated
  USING (
    NOT public.is_owner(auth.uid())
    AND trainee_id = auth.uid()
  )
  WITH CHECK (
    NOT public.is_owner(auth.uid())
    AND trainee_id = auth.uid()
  );

DROP POLICY IF EXISTS progress_photos_trainee_delete ON public.progress_photos;
CREATE POLICY progress_photos_trainee_delete ON public.progress_photos
  FOR DELETE TO authenticated
  USING (
    NOT public.is_owner(auth.uid())
    AND trainee_id = auth.uid()
  );

DROP POLICY IF EXISTS user_preferences_select ON public.user_preferences;
CREATE POLICY user_preferences_select ON public.user_preferences FOR SELECT TO authenticated USING (user_id = auth.uid());

DROP POLICY IF EXISTS user_preferences_insert ON public.user_preferences;
CREATE POLICY user_preferences_insert ON public.user_preferences FOR INSERT TO authenticated WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS user_preferences_update ON public.user_preferences;
CREATE POLICY user_preferences_update ON public.user_preferences FOR UPDATE TO authenticated USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

COMMIT;
