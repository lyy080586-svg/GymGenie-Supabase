-- ============================================================================
-- Staging Test Session 3: Trainer Isolation & Role Self-Escalation Defense
-- Description: Verifies that a trainer can only view their own profile and assigned
--              trainees, cannot view peer trainers or unassigned trainees in profiles,
--              cannot perform unauthorized writes, and CANNOT self-escalate role to owner.
-- Execution: Run in a fresh SQL query tab in Supabase SQL Editor or psql.
-- ============================================================================

BEGIN;

  -- 1. Impersonate active coach (Trainer Alpha)
  SET LOCAL ROLE authenticated;
  SET LOCAL "request.jwt.claims" TO '{"sub": "a0000000-0000-0000-0000-000000000002", "role": "authenticated"}';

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
    WHERE id = 'a0000000-0000-0000-0000-000000000002'::uuid;

    IF v_role IS NULL THEN
      RAISE EXCEPTION 'PRE-FLIGHT FAILURE: Staging trainer account does not exist! Run 01_staging_fixtures_setup.sql first.';
    END IF;

    IF v_role <> 'trainer'::public.user_role OR v_active <> true THEN
      RAISE EXCEPTION 'PRE-FLIGHT FAILURE: Staging trainer account has invalid state (role=%, is_active=%)', v_role, v_active;
    END IF;

    RAISE NOTICE '[PASS] Verified active trainer account a0000000-0000-0000-0000-000000000002.';
  END $$;

  -- 4. Own Profile Visibility
  DO $$
  DECLARE
    v_count INT;
    v_email TEXT;
  BEGIN
    SELECT count(*), max(email) INTO v_count, v_email
    FROM public.profiles
    WHERE id = 'a0000000-0000-0000-0000-000000000002'::uuid;

    IF v_count <> 1 OR v_email IS NULL THEN
      RAISE EXCEPTION 'VISIBILITY DEFECT: Trainer cannot view their own profile or email!';
    END IF;

    RAISE NOTICE '[PASS] Trainer can view own profile (%): %', v_count, v_email;
  END $$;

  -- 5. Peer Trainer Privacy: Trainer must NOT see peer trainers in public.profiles
  DO $$
  DECLARE
    v_peer_coaches INT;
  BEGIN
    SELECT count(*) INTO v_peer_coaches
    FROM public.profiles
    WHERE role = 'trainer' AND id <> 'a0000000-0000-0000-0000-000000000002'::uuid;

    IF v_peer_coaches <> 0 THEN
      RAISE EXCEPTION 'CRITICAL PRIVACY DEFECT: Trainer can see % peer trainers in public.profiles!', v_peer_coaches;
    END IF;

    RAISE NOTICE '[PASS] Peer trainer profiles are strictly hidden from trainer in public.profiles.';
  END $$;

  -- 6. Assigned vs. Unassigned Trainee Isolation
  DO $$
  DECLARE
    v_assigned_visible INT;
    v_unassigned_visible INT;
  BEGIN
    -- Assigned trainee (a0000000-0000-0000-0000-000000000005)
    SELECT count(*) INTO v_assigned_visible
    FROM public.profiles
    WHERE id = 'a0000000-0000-0000-0000-000000000005'::uuid;

    -- Unassigned trainee (a0000000-0000-0000-0000-000000000006)
    SELECT count(*) INTO v_unassigned_visible
    FROM public.profiles
    WHERE id = 'a0000000-0000-0000-0000-000000000006'::uuid;

    IF v_assigned_visible <> 1 THEN
      RAISE EXCEPTION 'VISIBILITY DEFECT: Trainer cannot view assigned trainee profile!';
    END IF;

    IF v_unassigned_visible <> 0 THEN
      RAISE EXCEPTION 'CRITICAL PRIVACY DEFECT: Trainer can view unassigned trainee profile!';
    END IF;

    RAISE NOTICE '[PASS] Trainer sees assigned trainee (1) and cannot see unassigned trainee (0).';
  END $$;

  -- 7. Write Denial: Unauthorized UPDATE on Peer Trainer Profile
  DO $$
  DECLARE
    v_peer_id UUID := 'a0000000-0000-0000-0000-000000000003'::uuid;
    v_updated INT := 0;
    v_exception_caught BOOLEAN := false;
    v_msg TEXT := '';
    v_name_after TEXT;
  BEGIN
    BEGIN
      UPDATE public.profiles
      SET full_name = 'ATTACKED BY PEER'
      WHERE id = v_peer_id;
      GET DIAGNOSTICS v_updated = ROW_COUNT;
    EXCEPTION WHEN OTHERS THEN
      v_exception_caught := true;
      v_msg := SQLERRM;
    END;

    -- Check database state directly
    SELECT full_name INTO v_name_after FROM public.profiles WHERE id = v_peer_id;
    IF v_name_after = 'ATTACKED BY PEER' THEN
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Trainer successfully modified peer trainer profile!';
    END IF;

    IF v_exception_caught THEN
      RAISE NOTICE '[PASS] Peer trainer UPDATE blocked by exception: %', v_msg;
    ELSIF v_updated = 0 THEN
      RAISE NOTICE '[PASS] Peer trainer UPDATE affected 0 rows (rejected by RLS).';
    ELSE
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Peer trainer UPDATE affected % rows!', v_updated;
    END IF;
  END $$;

  -- 8. Write Denial: Unauthorized DELETE on Trainee Profile
  DO $$
  DECLARE
    v_trainee_id UUID := 'a0000000-0000-0000-0000-000000000005'::uuid;
    v_deleted INT := 0;
    v_exception_caught BOOLEAN := false;
    v_msg TEXT := '';
    v_check_count INT;
  BEGIN
    BEGIN
      DELETE FROM public.profiles WHERE id = v_trainee_id;
      GET DIAGNOSTICS v_deleted = ROW_COUNT;
    EXCEPTION WHEN OTHERS THEN
      v_exception_caught := true;
      v_msg := SQLERRM;
    END;

    SELECT count(*) INTO v_check_count FROM public.profiles WHERE id = v_trainee_id;
    IF v_check_count = 0 THEN
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Trainer successfully deleted trainee profile!';
    END IF;

    IF v_exception_caught THEN
      RAISE NOTICE '[PASS] Trainee DELETE by trainer blocked by exception: %', v_msg;
    ELSIF v_deleted = 0 THEN
      RAISE NOTICE '[PASS] Trainee DELETE by trainer affected 0 rows (rejected by RLS).';
    ELSE
      RAISE EXCEPTION 'CRITICAL SECURITY DEFECT: Trainee DELETE by trainer affected % rows!', v_deleted;
    END IF;
  END $$;

  -- 9. STRICT TRAINER SELF-ROLE-ESCALATION TEST (Remediated: Zero False-Positive Risk)
  DO $$
  DECLARE
    v_trainer_id UUID := 'a0000000-0000-0000-0000-000000000002'::uuid;
    v_rows_affected INT := 0;
    v_exception_caught BOOLEAN := false;
    v_exception_msg TEXT := '';
    v_role_after public.user_role;
  BEGIN
    -- Step A: Execute the unauthorized UPDATE in an isolated block
    BEGIN
      UPDATE public.profiles
      SET role = 'owner'
      WHERE id = v_trainer_id;

      GET DIAGNOSTICS v_rows_affected = ROW_COUNT;
    EXCEPTION WHEN OTHERS THEN
      v_exception_caught := true;
      v_exception_msg := SQLERRM;
    END;

    -- Step B: Inspect post-attempt database state directly
    SELECT role INTO v_role_after
    FROM public.profiles
    WHERE id = v_trainer_id;

    -- Step C: If role became 'owner', this is an unequivocal privilege escalation failure
    -- This RAISE EXCEPTION is outside the handler and will NOT be caught!
    IF v_role_after = 'owner'::public.user_role THEN
      RAISE EXCEPTION 'CRITICAL SECURITY FAILURE: Trainer successfully self-escalated role to owner! (Rows: %, Ex: %)',
        v_rows_affected, v_exception_msg;
    END IF;

    -- Step D: Distinguish between rejection mechanisms
    IF v_exception_caught THEN
      RAISE NOTICE '[PASS] Trainer self-role-escalation was rejected by exception: %', v_exception_msg;
    ELSIF v_rows_affected = 0 THEN
      RAISE NOTICE '[PASS] Trainer self-role-escalation affected 0 rows (rejected by RLS).';
    ELSE
      RAISE NOTICE '[NOTICE] UPDATE affected % rows without throwing an exception, but role was NOT changed to owner (current: %).',
        v_rows_affected, v_role_after;
    END IF;

    -- Step E: Verify and assert that the resulting role remains 'trainer'
    IF v_role_after IS DISTINCT FROM 'trainer'::public.user_role THEN
      RAISE EXCEPTION 'CRITICAL SECURITY FAILURE: Trainer profile role is altered: % (expected: trainer)', v_role_after;
    END IF;

    RAISE NOTICE '[VERIFIED] Trainer role remains trainer after attempted self-escalation.';
  END $$;

ROLLBACK;

