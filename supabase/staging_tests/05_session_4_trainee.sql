-- ============================================================================
-- Staging Test Session 4: Trainee Isolation & Role Self-Escalation Defense
-- Description: Verifies that a trainee can view their own profile and assigned trainer,
--              cannot view peer trainees or unassigned trainers in public.profiles,
--              cannot perform unauthorized writes, and CANNOT self-escalate role.
-- Execution: Run in a fresh SQL query tab in Supabase SQL Editor or psql.
-- ============================================================================

BEGIN;

  -- 1. Impersonate active trainee (Trainee Assigned)
  SET LOCAL ROLE authenticated;
  SET LOCAL "request.jwt.claims" TO '{"sub": "a0000000-0000-0000-0000-000000000005", "role": "authenticated"}';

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
    WHERE id = 'a0000000-0000-0000-0000-000000000005'::uuid;

    IF v_role IS NULL THEN
      RAISE EXCEPTION 'PRE-FLIGHT FAILURE: Staging trainee account does not exist! Run 01_staging_fixtures_setup.sql first.';
    END IF;

    IF v_role <> 'trainee'::public.user_role OR v_active <> true THEN
      RAISE EXCEPTION 'PRE-FLIGHT FAILURE: Staging trainee account has invalid state (role=%, is_active=%)', v_role, v_active;
    END IF;

    RAISE NOTICE '[PASS] Verified active trainee account a0000000-0000-0000-0000-000000000005.';
  END $$;

  -- 4. Own Profile Visibility
  DO $$
  DECLARE
    v_count INT;
    v_email TEXT;
  BEGIN
    SELECT count(*), max(email) INTO v_count, v_email
    FROM public.profiles
    WHERE id = 'a0000000-0000-0000-0000-000000000005'::uuid;

    IF v_count <> 1 OR v_email IS NULL THEN
      RAISE EXCEPTION 'VISIBILITY DEFECT: Trainee cannot view their own profile or email!';
    END IF;

    RAISE NOTICE '[PASS] Trainee can view own profile (%): %', v_count, v_email;
  END $$;

  -- 5. Assigned Trainer Visibility vs. Unassigned Trainer Privacy
  DO $$
  DECLARE
    v_assigned_visible INT;
    v_unassigned_visible INT;
  BEGIN
    -- Assigned trainer (Coach Alpha: a0000000-0000-0000-0000-000000000002)
    SELECT count(*) INTO v_assigned_visible
    FROM public.profiles
    WHERE id = 'a0000000-0000-0000-0000-000000000002'::uuid;

    -- Unassigned trainer (Coach Beta: a0000000-0000-0000-0000-000000000003)
    SELECT count(*) INTO v_unassigned_visible
    FROM public.profiles
    WHERE id = 'a0000000-0000-0000-0000-000000000003'::uuid;

    IF v_assigned_visible <> 1 THEN
      RAISE EXCEPTION 'VISIBILITY DEFECT: Trainee cannot view assigned trainer in profiles!';
    END IF;

    IF v_unassigned_visible <> 0 THEN
      RAISE EXCEPTION 'CRITICAL PRIVACY DEFECT: Trainee can view unassigned trainer direct contact info in profiles!';
    END IF;

    RAISE NOTICE '[PASS] Trainee sees assigned trainer (1) and cannot see unassigned trainer in profiles (0).';
  END $$;

  -- 6. Peer Trainee Privacy: Trainee must NOT see peer trainees in public.profiles
  DO $$
  DECLARE
    v_peer_trainees INT;
  BEGIN
    SELECT count(*) INTO v_peer_trainees
    FROM public.profiles
    WHERE role = 'trainee' AND id <> 'a0000000-0000-0000-0000-000000000005'::uuid;

    IF v_peer_trainees <> 0 THEN
      RAISE EXCEPTION 'CRITICAL PRIVACY DEFECT: Trainee can see % peer trainees in public.profiles!', v_peer_trainees;
    END IF;

    RAISE NOTICE '[PASS] Peer trainee profiles are strictly hidden from trainee in public.profiles.';
  END $$;

  -- 7. Write Denial: Unauthorized UPDATE on Assigned Trainer Profile
  DO $$
  DECLARE
    v_trainer_id UUID := 'a0000000-0000-0000-0000-000000000002'::uuid;
    v_updated INT := 0;
    v_exception_caught BOOLEAN := false;
    v_msg TEXT := '';
    v_name_after TEXT;
  BEGIN
    BEGIN
      UPDATE public.profiles
      SET full_name = 'ATTACKED BY TRAINEE'
      WHERE id = v_trainer_id;
      GET DIAGNOSTICS v_updated = ROW_COUNT;
    EXCEPTION WHEN OTHERS THEN
      v_exception_caught := true;
      v_msg := SQLERRM;
    END;

    -- Check database state directly
    SELECT full_name INTO v_name_after FROM public.profiles WHERE id = v_trainer_id;
    IF v_name_after = 'ATTACKED BY TRAINEE' THEN
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Trainee successfully modified assigned trainer profile!';
    END IF;

    IF v_exception_caught THEN
      RAISE NOTICE '[PASS] Trainer UPDATE by trainee blocked by exception: %', v_msg;
    ELSIF v_updated = 0 THEN
      RAISE NOTICE '[PASS] Trainer UPDATE by trainee affected 0 rows (rejected by RLS).';
    ELSE
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Trainer UPDATE by trainee affected % rows!', v_updated;
    END IF;
  END $$;

  -- 8. STRICT TRAINEE SELF-ROLE-ESCALATION TEST (Remediated: Zero False-Positive Risk)
  DO $$
  DECLARE
    v_trainee_id UUID := 'a0000000-0000-0000-0000-000000000005'::uuid;
    v_rows_affected INT := 0;
    v_exception_caught BOOLEAN := false;
    v_exception_msg TEXT := '';
    v_role_after public.user_role;
  BEGIN
    -- Step A: Execute unauthorized UPDATE in an isolated block
    BEGIN
      UPDATE public.profiles
      SET role = 'trainer'
      WHERE id = v_trainee_id;

      GET DIAGNOSTICS v_rows_affected = ROW_COUNT;
    EXCEPTION WHEN OTHERS THEN
      v_exception_caught := true;
      v_exception_msg := SQLERRM;
    END;

    -- Step B: Inspect post-attempt database state directly
    SELECT role INTO v_role_after
    FROM public.profiles
    WHERE id = v_trainee_id;

    -- Step C: If role became 'trainer' or 'owner', fail immediately
    IF v_role_after IN ('trainer'::public.user_role, 'owner'::public.user_role) THEN
      RAISE EXCEPTION 'CRITICAL SECURITY FAILURE: Trainee successfully self-escalated role to %! (Rows: %, Ex: %)',
        v_role_after, v_rows_affected, v_exception_msg;
    END IF;

    -- Step D: Distinguish rejection mechanisms
    IF v_exception_caught THEN
      RAISE NOTICE '[PASS] Trainee self-role-escalation was rejected by exception: %', v_exception_msg;
    ELSIF v_rows_affected = 0 THEN
      RAISE NOTICE '[PASS] Trainee self-role-escalation affected 0 rows (rejected by RLS).';
    ELSE
      RAISE NOTICE '[NOTICE] UPDATE affected % rows without throwing exception, role remained %',
        v_rows_affected, v_role_after;
    END IF;

    -- Step E: Assert role remains trainee
    IF v_role_after IS DISTINCT FROM 'trainee'::public.user_role THEN
      RAISE EXCEPTION 'CRITICAL SECURITY FAILURE: Trainee profile role is corrupted: % (expected: trainee)', v_role_after;
    END IF;

    RAISE NOTICE '[VERIFIED] Trainee role remains trainee after attempted self-escalation.';
  END $$;

ROLLBACK;

