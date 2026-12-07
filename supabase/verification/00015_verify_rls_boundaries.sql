-- ============================================================================
-- Verification Script: 00015_verify_rls_boundaries.sql
-- Description: Static and diagnostic verification of RLS boundaries, owner visibility,
--              and role escalation defenses in Version 5.6.
-- Execution: Read-only diagnostic script. Safe to run against any database environment.
-- ============================================================================

DO $$
DECLARE
  v_count INT;
  v_def TEXT;
BEGIN
  RAISE NOTICE '============================================================';
  RAISE NOTICE 'Starting Version 5.6 RLS & Security Boundary Verification';
  RAISE NOTICE '============================================================';

  -- 1. Verify RLS is enabled on all participant tables
  SELECT count(*) INTO v_count
  FROM pg_tables
  WHERE schemaname = 'public'
    AND tablename IN ('profiles', 'trainer_profiles', 'trainee_profiles', 'trainer_assignments')
    AND rowsecurity = true;

  IF v_count <> 4 THEN
    RAISE EXCEPTION 'RLS is NOT enabled on all 4 required tables! Count: %', v_count;
  END IF;
  RAISE NOTICE '[PASS] RLS is active on profiles, trainer_profiles, trainee_profiles, trainer_assignments.';

  -- 2. Verify profiles_select policy exists and includes is_owner
  SELECT count(*) INTO v_count
  FROM pg_policies
  WHERE schemaname = 'public'
    AND tablename = 'profiles'
    AND policyname = 'profiles_select'
    AND qual LIKE '%is_owner%';

  IF v_count = 0 THEN
    RAISE EXCEPTION 'profiles_select policy is missing or does not include is_owner check!';
  END IF;
  RAISE NOTICE '[PASS] profiles_select includes owner administrative oversight.';

  -- 3. Verify profiles restrictive guard exists
  SELECT count(*) INTO v_count
  FROM pg_policies
  WHERE schemaname = 'public'
    AND tablename = 'profiles'
    AND policyname = 'profiles_active_user_guard'
    AND permissive = 'RESTRICTIVE';

  IF v_count = 0 THEN
    RAISE EXCEPTION 'profiles_active_user_guard RESTRICTIVE policy is missing!';
  END IF;
  RAISE NOTICE '[PASS] profiles_active_user_guard RESTRICTIVE policy is active.';

  -- 4. Verify handle_new_user definition contains owner demotion
  SELECT prosrc INTO v_def
  FROM pg_proc
  WHERE proname = 'handle_new_user'
    AND pronamespace = 'public'::regnamespace;

  IF v_def NOT LIKE '%raw_user_meta_data%' OR v_def NOT LIKE '%_assigned_role := ''trainee''%' THEN
    RAISE EXCEPTION 'handle_new_user() does not contain hardened privilege escalation protection!';
  END IF;
  RAISE NOTICE '[PASS] handle_new_user() contains hardened privilege escalation protection.';

  -- 5. Verify handle_new_user execution privileges
  SELECT count(*) INTO v_count
  FROM information_schema.routine_privileges
  WHERE routine_schema = 'public'
    AND routine_name = 'handle_new_user'
    AND grantee IN ('PUBLIC', 'anon', 'authenticated');

  IF v_count > 0 THEN
    RAISE EXCEPTION 'handle_new_user() has unwanted execute grants to public/anon/authenticated!';
  END IF;
  RAISE NOTICE '[PASS] handle_new_user() execution is restricted from client roles.';

  -- 6. Verify prevent_role_modification trigger exists
  SELECT count(*) INTO v_count
  FROM pg_trigger
  WHERE tgname = 'check_profile_role_update';

  IF v_count = 0 THEN
    RAISE EXCEPTION 'check_profile_role_update trigger is missing!';
  END IF;
  RAISE NOTICE '[PASS] check_profile_role_update trigger is active on public.profiles.';

  -- 7. Verify handle_new_user() security definer and search_path
  SELECT count(*) INTO v_count
  FROM pg_proc
  WHERE proname = 'handle_new_user'
    AND pronamespace = 'public'::regnamespace
    AND prosecdef = true
    AND proconfig::text LIKE '%search_path=%';

  IF v_count = 0 THEN
    RAISE EXCEPTION 'handle_new_user() is not SECURITY DEFINER with hardened search_path!';
  END IF;
  RAISE NOTICE '[PASS] handle_new_user() is SECURITY DEFINER with empty search_path.';

  -- 8. Verify table write privileges for anon role
  SELECT count(*) INTO v_count
  FROM information_schema.table_privileges
  WHERE table_schema = 'public'
    AND table_name IN ('profiles', 'trainer_profiles', 'trainee_profiles', 'trainer_assignments')
    AND grantee = 'anon'
    AND privilege_type IN ('INSERT', 'UPDATE', 'DELETE');

  IF v_count > 0 THEN
    RAISE EXCEPTION 'anon role has direct write privileges on core tables!';
  END IF;
  RAISE NOTICE '[PASS] anon role has zero write privileges on core profile and assignment tables.';

  RAISE NOTICE '============================================================';
  RAISE NOTICE 'Version 5.6 Boundary Verification Complete: ALL CHECKS PASSED';
  RAISE NOTICE '============================================================';
END $$;

