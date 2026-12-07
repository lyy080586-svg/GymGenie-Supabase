-- ==============================================================================
-- MIGRATION: 00016_mandatory_password_change.sql
-- DESCRIPTION: Proposed reference migration for tracking administrative password
--              resets and mandatory first-login password changes.
--
-- STATUS: PROPOSED / REFERENCE ONLY
-- IMPORTANT NOTICE: DO NOT EXECUTE DIRECTLY ON LIVE DATABASE WITHOUT EXPLICIT APPROVAL.
--
-- Note on Active Architecture:
-- The current GymGenie application enforces mandatory password changes using
-- Supabase GoTrue Auth metadata:
-- 1. admin-reset-password (Edge Function): Gym Owner sets temporary password and marks
--    app_metadata.must_change_password = true (authoritative) and user_metadata.must_change_password = true.
-- 2. complete-mandatory-password-change (Edge Function): Authenticated user sets new password;
--    the service_role key authoritatively updates the password and clears app_metadata.must_change_password
--    and user_metadata.must_change_password, preventing client-side bypass.
-- 3. Web & Mobile Client Guards: Read app_metadata.must_change_password as the authoritative
--    tamper-proof requirement, locking out all normal screens until successfully completed.
--
-- This script provides an optional schema extension if public.profiles mirroring
-- and database-level audit triggers are desired in future deployments.
-- ==============================================================================

-- 1. Optional column on public.profiles to mirror GoTrue state
ALTER TABLE public.profiles
ADD COLUMN IF NOT EXISTS must_change_password BOOLEAN NOT NULL DEFAULT FALSE;

COMMENT ON COLUMN public.profiles.must_change_password IS
'Indicates whether the user must set a new password upon their next login (set by Gym Owner via admin-reset-password).';

-- 2. Index for administrative queries filtering on pending password changes
CREATE INDEX IF NOT EXISTS idx_profiles_must_change_password
ON public.profiles(must_change_password)
WHERE must_change_password = TRUE;

-- 3. Security Definer RPC for setting mandatory password change flag
-- Can only be called by an authenticated active Gym Owner.
CREATE OR REPLACE FUNCTION public.set_user_must_change_password(
  p_target_user_id UUID,
  p_must_change BOOLEAN
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_caller_role TEXT;
  v_target_role TEXT;
  v_is_active BOOLEAN;
BEGIN
  -- 1. Verify caller is authenticated
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '42501';
  END IF;

  -- 2. Verify caller is an active gym owner
  SELECT role, is_active INTO v_caller_role, v_is_active
  FROM public.profiles
  WHERE id = auth.uid();

  IF v_caller_role != 'owner' OR v_is_active IS NOT TRUE THEN
    RAISE EXCEPTION 'Only active gym owners can modify password change policies'
      USING ERRCODE = '42501';
  END IF;

  -- 3. Verify target user exists and is not an owner or self
  SELECT role INTO v_target_role
  FROM public.profiles
  WHERE id = p_target_user_id;

  IF v_target_role IS NULL THEN
    RAISE EXCEPTION 'Target user not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_target_role = 'owner' OR p_target_user_id = auth.uid() THEN
    RAISE EXCEPTION 'Cannot enforce mandatory password change on gym owner accounts'
      USING ERRCODE = '42501';
  END IF;

  -- 4. Update the profile
  UPDATE public.profiles
  SET
    must_change_password = p_must_change,
    updated_at = NOW()
  WHERE id = p_target_user_id;

  -- 5. Audit log entry
  INSERT INTO public.audit_logs (
    event_type,
    user_id,
    target_id,
    details,
    created_at
  ) VALUES (
    'ADMIN_MANDATORY_PASSWORD_CHANGE_SET',
    auth.uid(),
    p_target_user_id,
    jsonb_build_object('must_change_password', p_must_change),
    NOW()
  );

  RETURN jsonb_build_object(
    'success', true,
    'target_user_id', p_target_user_id,
    'must_change_password', p_must_change
  );
END;
$$;

-- Revoke all by default, grant only to authenticated
REVOKE ALL ON FUNCTION public.set_user_must_change_password(UUID, BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.set_user_must_change_password(UUID, BOOLEAN) TO authenticated;

