-- ============================================================================
-- Migration: 00015_v5_6_owner_visibility_and_provisioning.sql
-- Description: GymGenie Version 5.6: Owner Visibility, Privilege Escalation Defense,
--              and Strict Escalation Verification.
--
-- Deployment Architecture Confirmation:
--   Single-gym per Supabase project ("Production-Hardened Multi-Tenant (Single Gym Isolation)").
--   Tenant isolation is established at the project / database boundary.
--   RLS policy `profiles_select` correctly grants active gym owners oversight across all
--   gym profiles, including inactive trainers and contact info (phone/email).
--
-- Security Corrections:
--   1. Hardens `handle_new_user()` so untrusted client signup metadata (`raw_user_meta_data`)
--      can NEVER grant the 'owner' role.
--   2. Enforces trusted owner provisioning: 'owner' role can only be assigned via server-controlled
--      `raw_app_meta_data` (service_role) or direct database administrator SQL bootstrap.
--   3. Restricts unauthenticated client-requested 'trainer' role to 'trainee' unless created
--      by an authenticated active gym owner or authorized via trusted `raw_app_meta_data`.
--   4. Preserves all RLS policies on profiles, trainer_profiles, and trainee_profiles.
-- ============================================================================

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Hardened handle_new_user() Trigger Function
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _assigned_role public.user_role := 'trainee';
  _raw_role text;
  _is_admin_metadata boolean := false;
BEGIN
  -- A. Check if role is specified in trusted raw_app_meta_data (service_role / admin only)
  IF NEW.raw_app_meta_data IS NOT NULL AND NEW.raw_app_meta_data ? 'role' THEN
    _raw_role := NEW.raw_app_meta_data->>'role';
    IF _raw_role IN ('owner', 'trainer', 'trainee') THEN
      _assigned_role := _raw_role::public.user_role;
      _is_admin_metadata := true;
    END IF;
  END IF;

  -- B. If not set via trusted app_metadata, evaluate raw_user_meta_data
  IF NOT _is_admin_metadata AND NEW.raw_user_meta_data IS NOT NULL AND NEW.raw_user_meta_data ? 'role' THEN
    _raw_role := NEW.raw_user_meta_data->>'role';

    -- CRITICAL PRIVILEGE ESCALATION DEFENSE:
    -- raw_user_meta_data is client-controlled and untrusted.
    -- It can NEVER grant the 'owner' role under any circumstances.
    IF _raw_role = 'owner' THEN
      -- Demote attempted owner self-assignment to standard trainee
      _assigned_role := 'trainee';
    ELSIF _raw_role = 'trainer' THEN
      -- Allow trainer role only if created by an authenticated active gym owner
      IF auth.uid() IS NOT NULL AND public.is_owner(auth.uid()) THEN
        _assigned_role := 'trainer';
      ELSE
        _assigned_role := 'trainee';
      END IF;
    ELSE
      _assigned_role := 'trainee';
    END IF;
  END IF;

  -- C. Insert into public.profiles
  INSERT INTO public.profiles (
    id,
    email,
    full_name,
    phone,
    role,
    is_active
  ) VALUES (
    NEW.id,
    COALESCE(NEW.email, ''),
    COALESCE(NEW.raw_user_meta_data->>'full_name', ''),
    NEW.raw_user_meta_data->>'phone',
    _assigned_role,
    true
  )
  ON CONFLICT (id) DO UPDATE SET
    email = EXCLUDED.email,
    full_name = CASE WHEN profiles.full_name = '' THEN EXCLUDED.full_name ELSE profiles.full_name END,
    phone = COALESCE(profiles.phone, EXCLUDED.phone),
    updated_at = now();

  -- D. Create role-specific sub-profile
  IF _assigned_role = 'trainer' THEN
    INSERT INTO public.trainer_profiles (id)
    VALUES (NEW.id)
    ON CONFLICT (id) DO NOTHING;
  ELSIF _assigned_role = 'trainee' THEN
    INSERT INTO public.trainee_profiles (id)
    VALUES (NEW.id)
    ON CONFLICT (id) DO NOTHING;
  END IF;

  -- E. Create default user preferences
  INSERT INTO public.user_preferences (id)
  VALUES (NEW.id)
  ON CONFLICT (id) DO NOTHING;

  RETURN NEW;
END;
$$;

-- Ensure permissions
ALTER FUNCTION public.handle_new_user() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.handle_new_user() FROM anon;
REVOKE ALL ON FUNCTION public.handle_new_user() FROM authenticated;
GRANT EXECUTE ON FUNCTION public.handle_new_user() TO postgres;
GRANT EXECUTE ON FUNCTION public.handle_new_user() TO service_role;

-- Ensure trigger is cleanly attached
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

COMMIT;

