-- ============================================================================
-- Staging Fixtures Cleanup Script: 06_staging_fixtures_cleanup.sql
-- Description: Safely and exclusively deletes test fixture accounts created
--              by 01_staging_fixtures_setup.sql.
-- Safety: Filters STRICTLY by raw_app_meta_data->>'gymgenie_test_fixture' = 'v5_6_2_staging_harness'.
--         Never deletes accounts based on email substring or broad criteria.
-- Execution: Run as postgres superuser in Supabase SQL Editor or psql after testing.
-- ============================================================================

BEGIN;

DO $$
DECLARE
  v_test_ids UUID[];
  v_deleted_count INT;
BEGIN
  -- 1. Identify test accounts strictly by the fixture tag in raw_app_meta_data
  SELECT array_agg(id) INTO v_test_ids
  FROM auth.users
  WHERE raw_app_meta_data->>'gymgenie_test_fixture' = 'v5_6_2_staging_harness'
    AND id = ANY(ARRAY[
      'a0000000-0000-0000-0000-000000000001'::uuid,
      'a0000000-0000-0000-0000-000000000002'::uuid,
      'a0000000-0000-0000-0000-000000000003'::uuid,
      'a0000000-0000-0000-0000-000000000004'::uuid,
      'a0000000-0000-0000-0000-000000000005'::uuid,
      'a0000000-0000-0000-0000-000000000006'::uuid
    ]);

  IF v_test_ids IS NULL OR array_length(v_test_ids, 1) = 0 THEN
    RAISE NOTICE '[NOTICE] No staging test fixture accounts found with tag gymgenie_test_fixture = v5_6_2_staging_harness. Zero mutations performed.';
    RETURN;
  END IF;

  -- A tag alone is not enough: verify reserved IDs still identify the exact
  -- fixture accounts and expected roles before deleting any account data.
  IF EXISTS (
    SELECT 1
    FROM auth.users AS u
    JOIN (VALUES
      ('a0000000-0000-0000-0000-000000000001'::uuid, 'staging_test_owner_v56@staging.gymgenie.internal', 'owner'),
      ('a0000000-0000-0000-0000-000000000002'::uuid, 'staging_test_coach_a_v56@staging.gymgenie.internal', 'trainer'),
      ('a0000000-0000-0000-0000-000000000003'::uuid, 'staging_test_coach_b_v56@staging.gymgenie.internal', 'trainer'),
      ('a0000000-0000-0000-0000-000000000004'::uuid, 'staging_test_coach_inactive_v56@staging.gymgenie.internal', 'trainer'),
      ('a0000000-0000-0000-0000-000000000005'::uuid, 'staging_test_trainee_a_v56@staging.gymgenie.internal', 'trainee'),
      ('a0000000-0000-0000-0000-000000000006'::uuid, 'staging_test_trainee_b_v56@staging.gymgenie.internal', 'trainee')
    ) AS expected(id, email, role) ON expected.id = u.id
    WHERE u.id = ANY(v_test_ids)
      AND (
        u.email IS DISTINCT FROM expected.email
        OR u.raw_app_meta_data->>'role' IS DISTINCT FROM expected.role
      )
  ) THEN
    RAISE EXCEPTION 'Fixture cleanup refused: a tagged account does not match its reserved fixture identity; no cleanup writes performed.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.profiles AS p
    JOIN auth.users AS u ON u.id = p.id
    WHERE p.id = ANY(v_test_ids)
      AND (
        p.email IS DISTINCT FROM u.email
        OR p.role::text IS DISTINCT FROM u.raw_app_meta_data->>'role'
      )
  ) THEN
    RAISE EXCEPTION 'Fixture cleanup refused: a profile does not match its tagged Auth account; no cleanup writes performed.';
  END IF;

  -- Refuse cleanup if an unexpected assignment references a fixture account.
  -- The expected harness assignment is deleted separately below; all other
  -- relationships must be reviewed manually before removing the account.
  IF EXISTS (
    SELECT 1
    FROM public.trainer_assignments AS ta
    WHERE (ta.trainer_id = ANY(v_test_ids) OR ta.trainee_id = ANY(v_test_ids))
      AND NOT (
        ta.id = 'a0000000-0000-0000-0000-000000000010'::uuid
        AND ta.trainer_id = 'a0000000-0000-0000-0000-000000000002'::uuid
        AND ta.trainee_id = 'a0000000-0000-0000-0000-000000000005'::uuid
      )
  ) THEN
    RAISE EXCEPTION 'Fixture cleanup refused: an unexpected trainer assignment references a fixture account; no cleanup writes performed.';
  END IF;

  RAISE NOTICE 'Found % staging test accounts targeted for cleanup: %',
    array_length(v_test_ids, 1), v_test_ids;

  -- 2. Delete test assignments
  DELETE FROM public.trainer_assignments
  WHERE id = 'a0000000-0000-0000-0000-000000000010'::uuid
    AND trainer_id = 'a0000000-0000-0000-0000-000000000002'::uuid
    AND trainee_id = 'a0000000-0000-0000-0000-000000000005'::uuid
    AND trainer_id = ANY(v_test_ids)
    AND trainee_id = ANY(v_test_ids);

  -- 3. Delete test sub-profiles
  DELETE FROM public.trainer_profiles WHERE id = ANY(v_test_ids);
  DELETE FROM public.trainee_profiles WHERE id = ANY(v_test_ids);
  DELETE FROM public.user_preferences WHERE id = ANY(v_test_ids);

  -- 4. Delete test profiles
  DELETE FROM public.profiles WHERE id = ANY(v_test_ids);

  -- 5. Delete test auth.users
  DELETE FROM auth.users WHERE id = ANY(v_test_ids);
  GET DIAGNOSTICS v_deleted_count = ROW_COUNT;

  RAISE NOTICE '[PASS] Successfully purged % staging test fixture accounts from auth.users and public tables.', v_deleted_count;
END $$;

COMMIT;

