-- ============================================================================
-- Staging Fixtures Setup Script: 01_staging_fixtures_setup.sql
-- Description: Idempotently creates dedicated staging test fixture accounts
--              for Version 5.6.2 security testing.
-- Execution: Run as postgres superuser in Supabase SQL Editor or psql.
-- Tag: raw_app_meta_data->>'gymgenie_test_fixture' = 'v5_6_2_staging_harness'
-- ============================================================================

BEGIN;

-- Refuse to reuse any reserved fixture ID unless the existing Auth account is
-- already owned by this exact harness. This guard must remain before all writes.
DO $fixture_ownership_preflight$
DECLARE
  v_fixture_ids CONSTANT UUID[] := ARRAY[
    'a0000000-0000-0000-0000-000000000001'::uuid,
    'a0000000-0000-0000-0000-000000000002'::uuid,
    'a0000000-0000-0000-0000-000000000003'::uuid,
    'a0000000-0000-0000-0000-000000000004'::uuid,
    'a0000000-0000-0000-0000-000000000005'::uuid,
    'a0000000-0000-0000-0000-000000000006'::uuid
  ];
  v_conflict_id UUID;
BEGIN
  SELECT u.id INTO v_conflict_id
  FROM auth.users AS u
  WHERE u.id = ANY(v_fixture_ids)
    AND COALESCE(u.raw_app_meta_data->>'gymgenie_test_fixture', '') <> 'v5_6_2_staging_harness'
  LIMIT 1;

  IF v_conflict_id IS NOT NULL THEN
    RAISE EXCEPTION 'Fixture ownership conflict in auth.users for reserved ID %; no fixture writes performed.', v_conflict_id;
  END IF;

  SELECT p.id INTO v_conflict_id
  FROM public.profiles AS p
  WHERE p.id = ANY(v_fixture_ids)
    AND NOT EXISTS (
      SELECT 1 FROM auth.users AS u
      WHERE u.id = p.id
        AND u.raw_app_meta_data->>'gymgenie_test_fixture' = 'v5_6_2_staging_harness'
    )
  LIMIT 1;

  IF v_conflict_id IS NOT NULL THEN
    RAISE EXCEPTION 'Fixture ownership conflict in public.profiles for reserved ID %; no fixture writes performed.', v_conflict_id;
  END IF;

  SELECT tp.id INTO v_conflict_id
  FROM public.trainer_profiles AS tp
  WHERE tp.id = ANY(v_fixture_ids)
    AND NOT EXISTS (
      SELECT 1 FROM auth.users AS u
      WHERE u.id = tp.id
        AND u.raw_app_meta_data->>'gymgenie_test_fixture' = 'v5_6_2_staging_harness'
    )
  LIMIT 1;

  IF v_conflict_id IS NOT NULL THEN
    RAISE EXCEPTION 'Fixture ownership conflict in public.trainer_profiles for reserved ID %; no fixture writes performed.', v_conflict_id;
  END IF;

  SELECT tp.id INTO v_conflict_id
  FROM public.trainee_profiles AS tp
  WHERE tp.id = ANY(v_fixture_ids)
    AND NOT EXISTS (
      SELECT 1 FROM auth.users AS u
      WHERE u.id = tp.id
        AND u.raw_app_meta_data->>'gymgenie_test_fixture' = 'v5_6_2_staging_harness'
    )
  LIMIT 1;

  IF v_conflict_id IS NOT NULL THEN
    RAISE EXCEPTION 'Fixture ownership conflict in public.trainee_profiles for reserved ID %; no fixture writes performed.', v_conflict_id;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.trainer_assignments AS ta
    WHERE ta.id = 'a0000000-0000-0000-0000-000000000010'::uuid
      AND NOT (
        ta.trainer_id = 'a0000000-0000-0000-0000-000000000002'::uuid
        AND ta.trainee_id = 'a0000000-0000-0000-0000-000000000005'::uuid
        AND EXISTS (
          SELECT 1 FROM auth.users AS u
          WHERE u.id = ta.trainer_id
            AND u.raw_app_meta_data->>'gymgenie_test_fixture' = 'v5_6_2_staging_harness'
        )
        AND EXISTS (
          SELECT 1 FROM auth.users AS u
          WHERE u.id = ta.trainee_id
            AND u.raw_app_meta_data->>'gymgenie_test_fixture' = 'v5_6_2_staging_harness'
        )
      )
  ) THEN
    RAISE EXCEPTION 'Fixture ownership conflict in public.trainer_assignments for the reserved assignment ID; no fixture writes performed.';
  END IF;
END;
$fixture_ownership_preflight$;

-- 1. Create or update test users in auth.users
INSERT INTO auth.users (
  id,
  instance_id,
  aud,
  role,
  email,
  encrypted_password,
  email_confirmed_at,
  raw_app_meta_data,
  raw_user_meta_data,
  created_at,
  updated_at
) VALUES 
  (
    'a0000000-0000-0000-0000-000000000001'::uuid,
    '00000000-0000-0000-0000-000000000000'::uuid,
    'authenticated',
    'authenticated',
    'staging_test_owner_v56@staging.gymgenie.internal',
    '$2a$10$dummyhashedpasswordfortestingpurposesonly00000000000000',
    now(),
    '{"provider": "email", "providers": ["email"], "role": "owner", "gymgenie_test_fixture": "v5_6_2_staging_harness"}'::jsonb,
    '{"full_name": "Staging Test Owner", "role": "owner"}'::jsonb,
    now(),
    now()
  ),
  (
    'a0000000-0000-0000-0000-000000000002'::uuid,
    '00000000-0000-0000-0000-000000000000'::uuid,
    'authenticated',
    'authenticated',
    'staging_test_coach_a_v56@staging.gymgenie.internal',
    '$2a$10$dummyhashedpasswordfortestingpurposesonly00000000000000',
    now(),
    '{"provider": "email", "providers": ["email"], "role": "trainer", "gymgenie_test_fixture": "v5_6_2_staging_harness"}'::jsonb,
    '{"full_name": "Staging Coach Alpha", "role": "trainer", "phone": "+1-555-0201"}'::jsonb,
    now(),
    now()
  ),
  (
    'a0000000-0000-0000-0000-000000000003'::uuid,
    '00000000-0000-0000-0000-000000000000'::uuid,
    'authenticated',
    'authenticated',
    'staging_test_coach_b_v56@staging.gymgenie.internal',
    '$2a$10$dummyhashedpasswordfortestingpurposesonly00000000000000',
    now(),
    '{"provider": "email", "providers": ["email"], "role": "trainer", "gymgenie_test_fixture": "v5_6_2_staging_harness"}'::jsonb,
    '{"full_name": "Staging Coach Beta", "role": "trainer", "phone": "+1-555-0202"}'::jsonb,
    now(),
    now()
  ),
  (
    'a0000000-0000-0000-0000-000000000004'::uuid,
    '00000000-0000-0000-0000-000000000000'::uuid,
    'authenticated',
    'authenticated',
    'staging_test_coach_inactive_v56@staging.gymgenie.internal',
    '$2a$10$dummyhashedpasswordfortestingpurposesonly00000000000000',
    now(),
    '{"provider": "email", "providers": ["email"], "role": "trainer", "gymgenie_test_fixture": "v5_6_2_staging_harness"}'::jsonb,
    '{"full_name": "Staging Coach Inactive", "role": "trainer", "phone": "+1-555-0203"}'::jsonb,
    now(),
    now()
  ),
  (
    'a0000000-0000-0000-0000-000000000005'::uuid,
    '00000000-0000-0000-0000-000000000000'::uuid,
    'authenticated',
    'authenticated',
    'staging_test_trainee_a_v56@staging.gymgenie.internal',
    '$2a$10$dummyhashedpasswordfortestingpurposesonly00000000000000',
    now(),
    '{"provider": "email", "providers": ["email"], "role": "trainee", "gymgenie_test_fixture": "v5_6_2_staging_harness"}'::jsonb,
    '{"full_name": "Staging Trainee Assigned", "role": "trainee", "phone": "+1-555-0204"}'::jsonb,
    now(),
    now()
  ),
  (
    'a0000000-0000-0000-0000-000000000006'::uuid,
    '00000000-0000-0000-0000-000000000000'::uuid,
    'authenticated',
    'authenticated',
    'staging_test_trainee_b_v56@staging.gymgenie.internal',
    '$2a$10$dummyhashedpasswordfortestingpurposesonly00000000000000',
    now(),
    '{"provider": "email", "providers": ["email"], "role": "trainee", "gymgenie_test_fixture": "v5_6_2_staging_harness"}'::jsonb,
    '{"full_name": "Staging Trainee Unassigned", "role": "trainee", "phone": "+1-555-0205"}'::jsonb,
    now(),
    now()
  )
ON CONFLICT (id) DO UPDATE SET
  raw_app_meta_data = EXCLUDED.raw_app_meta_data,
  raw_user_meta_data = EXCLUDED.raw_user_meta_data,
  email = EXCLUDED.email;

-- 2. Ensure public.profiles are initialized with exact required states
INSERT INTO public.profiles (id, email, full_name, phone, role, is_active)
VALUES
  ('a0000000-0000-0000-0000-000000000001'::uuid, 'staging_test_owner_v56@staging.gymgenie.internal', 'Staging Test Owner', '+1-555-0200', 'owner'::public.user_role, true),
  ('a0000000-0000-0000-0000-000000000002'::uuid, 'staging_test_coach_a_v56@staging.gymgenie.internal', 'Staging Coach Alpha', '+1-555-0201', 'trainer'::public.user_role, true),
  ('a0000000-0000-0000-0000-000000000003'::uuid, 'staging_test_coach_b_v56@staging.gymgenie.internal', 'Staging Coach Beta', '+1-555-0202', 'trainer'::public.user_role, true),
  ('a0000000-0000-0000-0000-000000000004'::uuid, 'staging_test_coach_inactive_v56@staging.gymgenie.internal', 'Staging Coach Inactive', '+1-555-0203', 'trainer'::public.user_role, false),
  ('a0000000-0000-0000-0000-000000000005'::uuid, 'staging_test_trainee_a_v56@staging.gymgenie.internal', 'Staging Trainee Assigned', '+1-555-0204', 'trainee'::public.user_role, true),
  ('a0000000-0000-0000-0000-000000000006'::uuid, 'staging_test_trainee_b_v56@staging.gymgenie.internal', 'Staging Trainee Unassigned', '+1-555-0205', 'trainee'::public.user_role, true)
ON CONFLICT (id) DO UPDATE SET
  email = EXCLUDED.email,
  full_name = EXCLUDED.full_name,
  phone = EXCLUDED.phone,
  role = EXCLUDED.role,
  is_active = EXCLUDED.is_active;

-- 3. Ensure sub-profiles exist
INSERT INTO public.trainer_profiles (id, specialization, bio)
VALUES
  ('a0000000-0000-0000-0000-000000000002'::uuid, 'HIIT & Mobility', 'Alpha Coach bio'),
  ('a0000000-0000-0000-0000-000000000003'::uuid, 'Strength & Hypertrophy', 'Beta Coach bio'),
  ('a0000000-0000-0000-0000-000000000004'::uuid, 'Rehab & Recovery', 'Inactive Coach bio')
ON CONFLICT (id) DO UPDATE SET
  specialization = EXCLUDED.specialization,
  bio = EXCLUDED.bio;

INSERT INTO public.trainee_profiles (id)
VALUES
  ('a0000000-0000-0000-0000-000000000005'::uuid),
  ('a0000000-0000-0000-0000-000000000006'::uuid)
ON CONFLICT (id) DO NOTHING;

-- 4. Establish Trainer-Trainee Assignment: Coach Alpha <-> Trainee Assigned
INSERT INTO public.trainer_assignments (id, trainer_id, trainee_id, is_active)
VALUES
  (
    'a0000000-0000-0000-0000-000000000010'::uuid,
    'a0000000-0000-0000-0000-000000000002'::uuid,
    'a0000000-0000-0000-0000-000000000005'::uuid,
    true
  )
ON CONFLICT (id) DO UPDATE SET
  trainer_id = EXCLUDED.trainer_id,
  trainee_id = EXCLUDED.trainee_id,
  is_active = true;

-- 5. Pre-flight verification of fixture accounts
DO $$
DECLARE
  v_count INT;
BEGIN
  SELECT count(*) INTO v_count
  FROM public.profiles
  WHERE id IN (
    'a0000000-0000-0000-0000-000000000001'::uuid,
    'a0000000-0000-0000-0000-000000000002'::uuid,
    'a0000000-0000-0000-0000-000000000003'::uuid,
    'a0000000-0000-0000-0000-000000000004'::uuid,
    'a0000000-0000-0000-0000-000000000005'::uuid,
    'a0000000-0000-0000-0000-000000000006'::uuid
  );

  IF v_count <> 6 THEN
    RAISE EXCEPTION 'Staging fixture setup verification failed! Expected 6 profiles, found: %', v_count;
  END IF;

  RAISE NOTICE '[PASS] All 6 dedicated staging test accounts successfully provisioned and verified.';
END $$;

COMMIT;

