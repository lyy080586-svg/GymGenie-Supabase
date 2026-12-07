-- =============================================================================
-- GymGenie — Storage Buckets & Storage Security Policies
-- =============================================================================
-- This migration initializes the storage buckets and enforces strict
-- storage-level Row Level Security on `storage.objects`.
--
-- CRITICAL SECURITY REQUIREMENT:
-- The Gym Owner must NEVER be able to read or download progress photos,
-- even via direct Supabase Storage requests.
-- =============================================================================

-- Ensure RLS is enabled on storage.objects

-- 1. Create storage buckets if they do not exist (or synchronize settings if existing)
INSERT INTO storage.buckets (id, name, public, avif_autodetection, file_size_limit, allowed_mime_types)
VALUES 
  ('avatars', 'avatars', true, false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif']),
  ('progress-photos', 'progress-photos', false, false, 10485760, ARRAY['image/jpeg', 'image/png', 'image/webp'])
ON CONFLICT (id) DO UPDATE SET
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

-- 2. Storage RLS Policies for 'avatars'
-- Everyone can read avatar pictures (public bucket)
DROP POLICY IF EXISTS "Public avatars are viewable by everyone" ON storage.objects;
CREATE POLICY "Public avatars are viewable by everyone"
ON storage.objects FOR SELECT
USING (bucket_id = 'avatars');

-- Authenticated users can upload their own avatar
-- File name convention: <user_id>-<timestamp>.<ext> or <user_id>/...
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

-- Users can update/replace their own avatar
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

-- Users can delete their previous avatar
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


-- 3. Storage RLS Policies for 'progress-photos'
-- CRITICAL: Gym Owner has ZERO access. Default deny.
-- Only the assigned trainer can read a trainee's progress photos.
-- File path convention: <trainee_id>/<year>/<month>/<before|after>.<ext>
DROP POLICY IF EXISTS "Assigned trainers can view trainee progress photos" ON storage.objects;
CREATE POLICY "Assigned trainers can view trainee progress photos"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND NOT public.is_owner(auth.uid()) -- Owner explicitly blocked
  AND (
    CASE
      -- Validate 36-character UUID format before attempting to cast to UUID
      WHEN (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      THEN public.is_trainer_of(auth.uid(), ((storage.foldername(name))[1])::UUID)
      ELSE false
    END
  )
);

-- Trainees can view their own progress photos
DROP POLICY IF EXISTS "Trainees can view their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can view their own progress photos"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND NOT public.is_owner(auth.uid()) -- Owner explicitly blocked
  AND (storage.foldername(name))[1] = auth.uid()::text
);

-- Trainees can upload their own progress photos
DROP POLICY IF EXISTS "Trainees can upload their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can upload their own progress photos"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'progress-photos'
  AND NOT public.is_owner(auth.uid()) -- Owner explicitly blocked
  AND (storage.foldername(name))[1] = auth.uid()::text
);

-- Trainees can update their own progress photos
DROP POLICY IF EXISTS "Trainees can update their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can update their own progress photos"
ON storage.objects FOR UPDATE
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND NOT public.is_owner(auth.uid()) -- Owner explicitly blocked
  AND (storage.foldername(name))[1] = auth.uid()::text
);

-- Trainees can delete their own progress photos
DROP POLICY IF EXISTS "Trainees can delete their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can delete their own progress photos"
ON storage.objects FOR DELETE
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND NOT public.is_owner(auth.uid()) -- Owner explicitly blocked
  AND (storage.foldername(name))[1] = auth.uid()::text
);
