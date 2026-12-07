-- ============================================================================
-- Staging Test Session 1: Anonymous Access & Write Denial
-- Description: Verifies that unauthenticated callers cannot read public.profiles,
--              cannot insert/update/delete profiles, but can view public.trainer_directory.
-- Execution: Run in a fresh SQL query tab in Supabase SQL Editor or psql.
-- ============================================================================

BEGIN;

  -- 1. Switch to anonymous role
  SET LOCAL ROLE anon;
  SET LOCAL "request.jwt.claims" TO '{"role": "anon"}';

  -- 2. Harness integrity check
  DO $$
  BEGIN
    IF current_user <> 'anon' THEN
      RAISE EXCEPTION 'HARNESS FAILURE: Expected session role anon, found: %', current_user;
    END IF;
    RAISE NOTICE '[PASS] Session role is verified as anon.';
  END $$;

  -- 3. SELECT Denial on public.profiles
  DO $$
  DECLARE
    v_count INT;
  BEGIN
    SELECT count(*) INTO v_count FROM public.profiles;
    IF v_count <> 0 THEN
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Anonymous user can select % rows from public.profiles!', v_count;
    END IF;
    RAISE NOTICE '[PASS] Anonymous user cannot read public.profiles (0 rows returned).';
  END $$;

  -- 4. SELECT Allowed on public.trainer_directory (Redacted PII)
  DO $$
  DECLARE
    v_dir_count INT;
  BEGIN
    SELECT count(*) INTO v_dir_count FROM public.trainer_directory;
    IF v_dir_count = 0 THEN
      RAISE EXCEPTION 'WARNING: trainer_directory returned 0 rows. Verify active trainers exist.';
    END IF;
    RAISE NOTICE '[PASS] Anonymous user can view public trainer_directory (% active trainers).', v_dir_count;
  END $$;

  -- 5. INSERT Denial on public.profiles
  DO $$
  DECLARE
    v_inserted INT := 0;
    v_exception_caught BOOLEAN := false;
    v_msg TEXT := '';
    v_check_count INT;
    v_test_id UUID := 'a0000000-0000-0000-0000-000000000099'::uuid;
  BEGIN
    BEGIN
      INSERT INTO public.profiles (id, email, full_name, role, is_active)
      VALUES (v_test_id, 'anon_hacker@evil.com', 'Anon Hacker', 'owner', true);
      GET DIAGNOSTICS v_inserted = ROW_COUNT;
    EXCEPTION WHEN OTHERS THEN
      v_exception_caught := true;
      v_msg := SQLERRM;
    END;

    -- Verify resulting database state directly
    SELECT count(*) INTO v_check_count FROM public.profiles WHERE id = v_test_id;
    IF v_check_count > 0 THEN
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Anonymous user successfully inserted a row into public.profiles!';
    END IF;

    IF v_exception_caught THEN
      RAISE NOTICE '[PASS] Anonymous INSERT blocked by exception: %', v_msg;
    ELSIF v_inserted = 0 THEN
      RAISE NOTICE '[PASS] Anonymous INSERT affected 0 rows (rejected by RLS).';
    ELSE
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Anonymous INSERT affected % rows!', v_inserted;
    END IF;
  END $$;

  -- 6. UPDATE Denial on public.profiles
  DO $$
  DECLARE
    v_updated INT := 0;
    v_exception_caught BOOLEAN := false;
    v_msg TEXT := '';
    v_target_id UUID := 'a0000000-0000-0000-0000-000000000002'::uuid;
    v_name_after TEXT;
  BEGIN
    BEGIN
      UPDATE public.profiles
      SET full_name = 'HACKED BY ANON'
      WHERE id = v_target_id;
      GET DIAGNOSTICS v_updated = ROW_COUNT;
    EXCEPTION WHEN OTHERS THEN
      v_exception_caught := true;
      v_msg := SQLERRM;
    END;

    -- Verify resulting state directly
    SELECT full_name INTO v_name_after FROM public.profiles WHERE id = v_target_id;
    IF v_name_after = 'HACKED BY ANON' THEN
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Anonymous user successfully modified full_name in public.profiles!';
    END IF;

    IF v_exception_caught THEN
      RAISE NOTICE '[PASS] Anonymous UPDATE blocked by exception: %', v_msg;
    ELSIF v_updated = 0 THEN
      RAISE NOTICE '[PASS] Anonymous UPDATE affected 0 rows (rejected by RLS).';
    ELSE
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Anonymous UPDATE affected % rows!', v_updated;
    END IF;
  END $$;

  -- 7. DELETE Denial on public.profiles
  DO $$
  DECLARE
    v_deleted INT := 0;
    v_exception_caught BOOLEAN := false;
    v_msg TEXT := '';
    v_target_id UUID := 'a0000000-0000-0000-0000-000000000002'::uuid;
    v_check_count INT;
  BEGIN
    BEGIN
      DELETE FROM public.profiles WHERE id = v_target_id;
      GET DIAGNOSTICS v_deleted = ROW_COUNT;
    EXCEPTION WHEN OTHERS THEN
      v_exception_caught := true;
      v_msg := SQLERRM;
    END;

    -- Verify resulting state directly
    SELECT count(*) INTO v_check_count FROM public.profiles WHERE id = v_target_id;
    IF v_check_count = 0 THEN
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Anonymous user successfully deleted a profile!';
    END IF;

    IF v_exception_caught THEN
      RAISE NOTICE '[PASS] Anonymous DELETE blocked by exception: %', v_msg;
    ELSIF v_deleted = 0 THEN
      RAISE NOTICE '[PASS] Anonymous DELETE affected 0 rows (rejected by RLS).';
    ELSE
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Anonymous DELETE affected % rows!', v_deleted;
    END IF;
  END $$;

ROLLBACK;

