# GymGenie — Supabase Storage Architecture & Security Blueprint

**Document Version:** 1.0.0  
**Storage Engine:** Supabase Storage (S3-compatible Object Store)  
**Security Standard:** Storage-Level Row Level Security on `storage.objects`

---

## 1. Storage Architecture Overview

GymGenie uses two dedicated storage buckets to segregate public profile assets from strictly confidential physical progress photographs:

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                       SUPABASE STORAGE BLUEPRINT                            │
├──────────────────────┬──────────────────────┬───────────────────────────────┤
│ PROPERTY             │ BUCKET 1: avatars    │ BUCKET 2: progress-photos     │
├──────────────────────┼──────────────────────┼───────────────────────────────┤
│ Visibility           │ Public (true)        │ Private (false)               │
├──────────────────────┼──────────────────────┼───────────────────────────────┤
│ Max File Size        │ 5 MB (5,242,880 B)   │ 10 MB (10,485,760 B)          │
├──────────────────────┼──────────────────────┼───────────────────────────────┤
│ Allowed MIME Types   │ image/jpeg, png,     │ image/jpeg, image/png,        │
│                      │ image/webp, gif      │ image/webp                    │
├──────────────────────┼──────────────────────┼───────────────────────────────┤
│ Primary Consumers    │ All Authenticated    │ Trainee (Upload/View Own)     │
│                      │ Users & UI Avatars   │ Assigned Trainer (View Only)  │
├──────────────────────┼──────────────────────┼───────────────────────────────┤
│ Gym Owner Access     │ Read / Upload Own    │ STRICTLY DENIED (HTTP 403)    │
├──────────────────────┼──────────────────────┼───────────────────────────────┤
│ Access Delivery      │ Permanent Public URL │ Time-limited Signed URLs (1h) │
└──────────────────────┴──────────────────────┴───────────────────────────────┘
```

---

## 2. Bucket 1: `avatars`

### 2.1 Purpose & Lifecycle Rules
- Stores user profile avatars for Gym Owners, Trainers, and Trainees.
- **Replacement Invariant (SRS Section 3.1):** When a user uploads a new profile image, the previous image file must be permanently removed from the bucket before updating `profiles.avatar_url`.
- Files are publicly cacheable via Supabase CDN.

### 2.2 File Naming & Folder Structure
The application employs a timestamped file name prefixed with the user's UUID:
```
avatars/{user_id}-{timestamp}.{ext}
```
*Example:* `avatars/11111111-1111-1111-1111-111111111111-1730419200000.webp`

*Alternative Folder Format:*
```
avatars/{user_id}/avatar.{ext}
```

### 2.3 Upload & Replacement Workflow in Code (`SettingsPage.tsx`)
1. User selects a photo via `<input type="file" accept="image/*" />`.
2. The application extracts the previous file name from `profile.avatar_url`.
3. If an existing image exists, it calls:
   ```javascript
   await supabase.storage.from('avatars').remove([oldPathMatch]);
   ```
4. Uploads the new image with timestamp suffix:
   ```javascript
   const fileName = `${profile.id}-${Date.now()}.${fileExt}`;
   await supabase.storage.from('avatars').upload(fileName, file, { upsert: true });
   ```
5. Resolves the public CDN URL:
   ```javascript
   const { data } = supabase.storage.from('avatars').getPublicUrl(fileName);
   await updateProfile({ avatar_url: data.publicUrl });
   ```

---

## 3. Bucket 2: `progress-photos`

### 3.1 Purpose & Privacy Rules
- Stores confidential monthly Before and After physical progress photographs.
- **Private Bucket:** Direct public access is disabled (`public: false`).
- **Owner Access Block (SRS Section 2.1 & 9.2):** The Gym Owner must NEVER have read, download, or signed-URL generation access to this bucket.
- **Assigned Trainer Only (SRS Section 2.2 & 7.2):** Only the trainer who possesses an active assignment to the trainee in `trainer_assignments` can generate signed URLs.
- **Monthly Rotation (SRS Section 7.2 & 10.1):** When a new calendar month begins, previous months' photos are purged by `cleanup_progress_photos()`.

### 3.2 File Naming & Folder Structure
```
progress-photos/{trainee_id}/{year}/{month}/{photo_type}.{ext}
```
- `{trainee_id}`: Valid UUID of the trainee.
- `{year}`: 4-digit year (e.g. `2026`).
- `{month}`: 1 or 2-digit integer between 1 and 12 (e.g. `10`).
- `{photo_type}`: `'before'` (start of month) or `'after'` (end of month).
- `{ext}`: `jpg`, `png`, or `webp`.

*Example Paths:*
- `progress-photos/44444444-4444-4444-4444-444444444444/2026/10/before.webp`
- `progress-photos/44444444-4444-4444-4444-444444444444/2026/10/after.webp`

### 3.3 Retrieval Workflow in Code (`progressPhotoService.ts`)
1. Trainer navigates to My Trainees -> Progress Photos tab.
2. Service queries metadata from `public.progress_photos`:
   ```javascript
   const { data } = await supabase.from('progress_photos')
     .select('*')
     .eq('trainee_id', traineeId)
     .eq('month', currentMonth)
     .eq('year', currentYear);
   ```
3. Generates a time-limited signed URL (valid for 3600 seconds / 1 hour):
   ```javascript
   const { data: signedData } = await supabase.storage
     .from('progress-photos')
     .createSignedUrl(photo.storage_path, 3600);
   ```
4. Renders side-by-side Before and After images.

---

## 4. Complete SQL Storage Initialization & RLS Script

Run this SQL block in the **Supabase SQL Editor** to initialize both buckets and enforce storage-level access controls:

```sql
-- =============================================================================
-- GYMGENIE — STORAGE BUCKETS & STORAGE OBJECTS RLS POLICIES
-- =============================================================================

-- 1. Create Buckets
INSERT INTO storage.buckets (id, name, public, avif_autodetection, file_size_limit, allowed_mime_types)
VALUES 
  ('avatars', 'avatars', true, false, 5242880, ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif']),
  ('progress-photos', 'progress-photos', false, false, 10485760, ARRAY['image/jpeg', 'image/png', 'image/webp'])
ON CONFLICT (id) DO UPDATE SET
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;


-- =============================================================================
-- 2. Storage Policies for 'avatars' (Public Read, Owner Manage Own)
-- =============================================================================

-- 2.1 Public Read
DROP POLICY IF EXISTS "Public avatars are viewable by everyone" ON storage.objects;
CREATE POLICY "Public avatars are viewable by everyone"
ON storage.objects FOR SELECT
USING (bucket_id = 'avatars');

-- 2.2 User Upload Own Avatar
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

-- 2.3 User Update Own Avatar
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

-- 2.4 User Delete Own Avatar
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


-- =============================================================================
-- 3. Storage Policies for 'progress-photos' (Strict Confidentiality)
-- =============================================================================

-- 3.1 Assigned Trainer Can View (Owner Explicitly Blocked)
DROP POLICY IF EXISTS "Assigned trainers can view trainee progress photos" ON storage.objects;
CREATE POLICY "Assigned trainers can view trainee progress photos"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND NOT public.is_owner(auth.uid()) -- CRITICAL: Owner Blocked
  AND public.is_trainer_of(
    auth.uid(),
    CASE
      WHEN (storage.foldername(name))[1] IS NOT NULL 
      THEN (storage.foldername(name))[1]::UUID
      ELSE (split_part(name, '/', 1))::UUID
    END
  )
);

-- 3.2 Trainee Can View Own Progress Photos
DROP POLICY IF EXISTS "Trainees can view their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can view their own progress photos"
ON storage.objects FOR SELECT
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND (
    CASE
      WHEN (storage.foldername(name))[1] IS NOT NULL 
      THEN (storage.foldername(name))[1]::UUID
      ELSE (split_part(name, '/', 1))::UUID
    END
  ) = auth.uid()
);

-- 3.3 Trainee Can Upload Own Progress Photos
DROP POLICY IF EXISTS "Trainees can upload their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can upload their own progress photos"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'progress-photos'
  AND (
    CASE
      WHEN (storage.foldername(name))[1] IS NOT NULL 
      THEN (storage.foldername(name))[1]::UUID
      ELSE (split_part(name, '/', 1))::UUID
    END
  ) = auth.uid()
);

-- 3.4 Trainee Can Delete Own Progress Photos
DROP POLICY IF EXISTS "Trainees can delete their own progress photos" ON storage.objects;
CREATE POLICY "Trainees can delete their own progress photos"
ON storage.objects FOR DELETE
TO authenticated
USING (
  bucket_id = 'progress-photos'
  AND (
    CASE
      WHEN (storage.foldername(name))[1] IS NOT NULL 
      THEN (storage.foldername(name))[1]::UUID
      ELSE (split_part(name, '/', 1))::UUID
    END
  ) = auth.uid()
);
```

---

## 5. Security Verification Queries for Storage

To verify bucket configurations and policies in the Supabase SQL Editor:

```sql
-- 1. Check bucket settings
SELECT id, name, public, file_size_limit, allowed_mime_types 
FROM storage.buckets 
WHERE id IN ('avatars', 'progress-photos');

-- 2. Verify all 8 storage policies are active
SELECT policyname, permissive, roles, cmd, qual, with_check 
FROM pg_policies 
WHERE schemaname = 'storage' AND tablename = 'objects'
ORDER BY policyname;
```

