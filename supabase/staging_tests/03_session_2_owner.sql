-- ============================================================================
-- Staging Test Session 2: Active Gym Owner Full Oversight
-- Description: Verifies that an authenticated active gym owner has full visibility
--              over all gym members (active and inactive trainers, trainees, email, phone)
--              and has authorized administrative update rights.
-- Execution: Run in a fresh SQL query tab in Supabase SQL Editor or psql.
-- ============================================================================

BEGIN;

  -- 1. Impersonate active gym owner
  SET LOCAL ROLE authenticated;
  SET LOCAL "request.jwt.claims" TO '{"sub": "a0000000-0000-0000-0000-000000000001", "role": "authenticated"}';

  -- 2. Harness integrity check
  DO $$
  BEGIN
    IF current_user <> 'authenticated' THEN
      RAISE EXCEPTION 'HARNESS FAILURE: Expected session role authenticated, found: %', current_user;
    END IF;
    RAISE NOTICE '[PASS] Session role is verified as authenticated.';
  END $$;

  -- 3. Pre-Flight Account Verification
  DO $$
  DECLARE
    v_role public.user_role;
    v_active BOOLEAN;
  BEGIN
    SELECT role, is_active INTO v_role, v_active
    FROM public.profiles
    WHERE id = 'a0000000-0000-0000-0000-000000000001'::uuid;

    IF v_role IS NULL THEN
      RAISE EXCEPTION 'PRE-FLIGHT FAILURE: Staging owner account does not exist! Run 01_staging_fixtures_setup.sql first.';
    END IF;

    IF v_role <> 'owner'::public.user_role OR v_active <> true THEN
      RAISE EXCEPTION 'PRE-FLIGHT FAILURE: Staging owner account has invalid state (role=%, is_active=%)', v_role, v_active;
    END IF;

    RAISE NOTICE '[PASS] Verified active owner account a0000000-0000-0000-0000-000000000001.';
  END $$;

  -- 4. Verify Owner SELECT Oversight across Active & Inactive Trainers
  DO $$
  DECLARE
    v_total_trainers INT;
    v_active_trainers INT;
    v_inactive_trainers INT;
    v_phone TEXT;
    v_email TEXT;
  BEGIN
    -- Count total trainers visible to owner
    SELECT count(*) INTO v_total_trainers
    FROM public.profiles
    WHERE role = 'trainer';

    SELECT count(*) INTO v_active_trainers
    FROM public.profiles
    WHERE role = 'trainer' AND is_active = true;

    SELECT count(*) INTO v_inactive_trainers
    FROM public.profiles
    WHERE role = 'trainer' AND is_active = false;

    IF v_inactive_trainers = 0 THEN
      RAISE EXCEPTION 'SECURITY VISIBILITY FAILURE: Inactive trainer is not visible to owner! (total=%, active=%, inactive=%)',
        v_total_trainers, v_active_trainers, v_inactive_trainers;
    END IF;

    -- Verify contact information is not redacted
    SELECT email, phone INTO v_email, v_phone
    FROM public.profiles
    WHERE id = 'a0000000-0000-0000-0000-000000000004'::uuid; -- Inactive Coach

    IF v_email IS NULL OR v_phone IS NULL THEN
      RAISE EXCEPTION 'SECURITY VISIBILITY FAILURE: Inactive trainer contact information was stripped! (email=%, phone=%)',
        v_email, v_phone;
    END IF;

    RAISE NOTICE '[PASS] Owner sees all % trainers (% active, % inactive) with complete contact info.',
      v_total_trainers, v_active_trainers, v_inactive_trainers;
  END $$;

  -- 5. Verify Owner SELECT Oversight across Trainees
  DO $$
  DECLARE
    v_trainees INT;
  BEGIN
    SELECT count(*) INTO v_trainees
    FROM public.profiles
    WHERE role = 'trainee';

    IF v_trainees < 2 THEN
      RAISE EXCEPTION 'SECURITY VISIBILITY FAILURE: Owner sees only % trainees (expected at least 2)', v_trainees;
    END IF;

    RAISE NOTICE '[PASS] Owner sees all % trainees in the system.', v_trainees;
  END $$;

  -- 6. Verify Owner Authorized Management UPDATE
  DO $$
  DECLARE
    v_target_id UUID := 'a0000000-0000-0000-0000-000000000005'::uuid;
    v_rows INT := 0;
    v_name_after TEXT;
  BEGIN
    UPDATE public.profiles
    SET full_name = 'Staging Trainee Assigned (Reviewed by Owner)'
    WHERE id = v_target_id;

    GET DIAGNOSTICS v_rows = ROW_COUNT;

    IF v_rows <> 1 THEN
      RAISE EXCEPTION 'MANAGEMENT DEFECT: Owner failed to update trainee profile (rows affected: %)', v_rows;
    END IF;

    SELECT full_name INTO v_name_after FROM public.profiles WHERE id = v_target_id;
    IF v_name_after <> 'Staging Trainee Assigned (Reviewed by Owner)' THEN
      RAISE EXCEPTION 'MANAGEMENT DEFECT: Trainee full_name not updated to expected value!';
    END IF;

    RAISE NOTICE '[PASS] Owner successfully updated trainee profile (verified state change).';
  END $$;

ROLLBACK;

