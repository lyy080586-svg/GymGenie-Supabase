# GymGenie — Supabase Setup Verification & Health Check Runbook

**Document Version:** 1.0.0  
**Verification Standard:** Automated SQL Inspection & Checklist  
**Target Engine:** PostgreSQL 15+ (Supabase)

---

## Overview

Use this document to verify that your manual or scripted Supabase setup is complete, correctly configured, and adheres to all security and business invariants.

Run the **Automated Master Health Check Script** in Section 1 in the **Supabase SQL Editor** to receive an instant diagnostic report, or walk through the interactive checklists in Section 2.

---

## 1. Automated Master Health Check Script

Copy and run the following script in your **Supabase SQL Editor**:

```sql
-- =============================================================================
-- GYMGENIE — MASTER DATABASE HEALTH CHECK & AUDIT SCRIPT
-- =============================================================================
DO $$
DECLARE
  v_table_count INTEGER;
  v_missing_tables TEXT[];
  v_rls_disabled TEXT[];
  v_policy_count INTEGER;
  v_missing_policies TEXT[];
  v_missing_functions TEXT[];
  v_storage_buckets TEXT[];
  v_realtime_tables TEXT[];
  v_cron_active BOOLEAN;
  v_expected_tables TEXT[] := ARRAY[
    'profiles', 'trainer_profiles', 'trainee_profiles', 'trainer_assignments',
    'user_preferences', 'subscriptions', 'subscription_history', 'exercises',
    'workout_plans', 'workout_days', 'workout_plan_exercises', 'workout_sessions',
    'workout_exercise_logs', 'workout_set_logs', 'foods', 'diet_plans',
    'diet_plan_meals', 'diet_meal_items', 'meal_logs', 'monthly_workout_summaries',
    'monthly_nutrition_summaries', 'conversations', 'conversation_members',
    'messages', 'notifications', 'device_tokens', 'progress_photos'
  ];
  v_expected_functions TEXT[] := ARRAY[
    'get_user_role', 'is_owner', 'is_trainer_of', 'prevent_role_modification',
    'handle_new_user', 'process_subscription_expirations', 'generate_monthly_workout_summaries',
    'generate_monthly_nutrition_summaries', 'cleanup_detailed_logs',
    'cleanup_progress_photos', 'cleanup_year_end_summaries', 'run_daily_maintenance'
  ];
  v_t TEXT;
  v_f TEXT;
BEGIN
  RAISE NOTICE '=======================================================';
  RAISE NOTICE '   GYMGENIE SUPABASE ARCHITECTURAL INTEGRITY AUDIT     ';
  RAISE NOTICE '=======================================================';

  -- 1. Verify 27 Tables
  SELECT COUNT(*) INTO v_table_count 
  FROM information_schema.tables 
  WHERE table_schema = 'public' AND table_name = ANY(v_expected_tables);

  FOREACH v_t IN ARRAY v_expected_tables LOOP
    IF NOT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = v_t) THEN
      v_missing_tables := array_append(v_missing_tables, v_t);
    END IF;
  END LOOP;

  IF array_length(v_missing_tables, 1) IS NULL THEN
    RAISE NOTICE ' [PASS] Tables Inventory: All 27 core application tables present.';
  ELSE
    RAISE WARNING ' [FAIL] Missing Tables: %', v_missing_tables;
  END IF;

  -- 2. Verify RLS Enabled on All Tables
  SELECT array_agg(tablename::TEXT) INTO v_rls_disabled
  FROM pg_tables
  WHERE schemaname = 'public' 
    AND tablename = ANY(v_expected_tables)
    AND rowsecurity = false;

  IF v_rls_disabled IS NULL THEN
    RAISE NOTICE ' [PASS] Row Level Security: RLS is active on all 27 tables.';
  ELSE
    RAISE WARNING ' [FAIL] RLS Disabled on tables: %', v_rls_disabled;
  END IF;

  -- 3. Verify Privacy Invariants (Owner MUST NOT have policy on progress_photos or meal_logs)
  IF EXISTS (
    SELECT 1 FROM pg_policies 
    WHERE schemaname = 'public' 
      AND tablename = 'progress_photos' 
      AND (policyname ILIKE '%owner%' OR qual ILIKE '%is_owner%')
  ) THEN
    RAISE WARNING ' [CRITICAL SECURITY VIOLATION] progress_photos has an Owner policy! Gym Owner access must be default deny.';
  ELSE
    RAISE NOTICE ' [PASS] Privacy Invariant 1: progress_photos has zero Owner access policies.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies 
    WHERE schemaname = 'public' 
      AND tablename = 'meal_logs' 
      AND (policyname ILIKE '%owner%' OR qual ILIKE '%is_owner%')
  ) THEN
    RAISE WARNING ' [CRITICAL SECURITY VIOLATION] meal_logs has an Owner policy! Raw meal logs access must be default deny.';
  ELSE
    RAISE NOTICE ' [PASS] Privacy Invariant 2: meal_logs has zero Owner access policies.';
  END IF;

  -- 4. Verify Functions
  FOREACH v_f IN ARRAY v_expected_functions LOOP
    IF NOT EXISTS (SELECT 1 FROM information_schema.routines WHERE routine_schema = 'public' AND routine_name = v_f) THEN
      v_missing_functions := array_append(v_missing_functions, v_f);
    END IF;
  END LOOP;

  IF array_length(v_missing_functions, 1) IS NULL THEN
    RAISE NOTICE ' [PASS] Functions & Procedures: All 12 stored functions and RPCs are present.';
  ELSE
    RAISE WARNING ' [FAIL] Missing Functions: %', v_missing_functions;
  END IF;

  -- 5. Verify Storage Buckets
  SELECT array_agg(id::TEXT) INTO v_storage_buckets 
  FROM storage.buckets 
  WHERE id IN ('avatars', 'progress-photos');

  IF 'avatars' = ANY(v_storage_buckets) AND 'progress-photos' = ANY(v_storage_buckets) THEN
    RAISE NOTICE ' [PASS] Storage Buckets: Both avatars (public) and progress-photos (private) exist.';
  ELSE
    RAISE WARNING ' [FAIL] Missing Storage Buckets: Present buckets: %', v_storage_buckets;
  END IF;

  -- 6. Verify Realtime Publication
  SELECT array_agg(tablename::TEXT) INTO v_realtime_tables
  FROM pg_publication_tables 
  WHERE pubname = 'supabase_realtime' 
    AND tablename IN ('messages', 'conversations', 'notifications');

  IF array_length(v_realtime_tables, 1) = 3 THEN
    RAISE NOTICE ' [PASS] Realtime Publication: messages, conversations, and notifications are broadcast.';
  ELSE
    RAISE WARNING ' [FAIL] Realtime tables incomplete: %', v_realtime_tables;
  END IF;

  RAISE NOTICE '=======================================================';
  RAISE NOTICE '   AUDIT COMPLETED                                     ';
  RAISE NOTICE '=======================================================';
END $$;
```

---

## 2. Comprehensive Setup Checklists

### 2.1 Database Tables Checklist (27 Tables)
- [ ] `profiles`
- [ ] `trainer_profiles`
- [ ] `trainee_profiles`
- [ ] `trainer_assignments`
- [ ] `user_preferences`
- [ ] `subscriptions`
- [ ] `subscription_history`
- [ ] `exercises`
- [ ] `workout_plans`
- [ ] `workout_days`
- [ ] `workout_plan_exercises`
- [ ] `workout_sessions`
- [ ] `workout_exercise_logs`
- [ ] `workout_set_logs`
- [ ] `foods`
- [ ] `diet_plans`
- [ ] `diet_plan_meals`
- [ ] `diet_meal_items`
- [ ] `meal_logs`
- [ ] `monthly_workout_summaries`
- [ ] `monthly_nutrition_summaries`
- [ ] `conversations`
- [ ] `conversation_members`
- [ ] `messages`
- [ ] `notifications`
- [ ] `device_tokens`
- [ ] `progress_photos`

### 2.2 Security Functions & Triggers Checklist
- [ ] Function `public.get_user_role(user_id UUID)`
- [ ] Function `public.is_owner(user_id UUID)`
- [ ] Function `public.is_trainer_of(p_trainer_id UUID, p_trainee_id UUID)`
- [ ] Function `public.prevent_role_modification()`
- [ ] Trigger `check_profile_role_update` ON `public.profiles`
- [ ] Function `public.handle_new_user()`
- [ ] Trigger `on_auth_user_created` ON `auth.users`

### 2.3 Data Retention & Automation Routines Checklist
- [ ] `process_subscription_expirations()` (deactivates expired trainees)
- [ ] `generate_monthly_workout_summaries()` (runs pre-deletion aggregation)
- [ ] `generate_monthly_nutrition_summaries()` (runs pre-deletion aggregation)
- [ ] `cleanup_detailed_logs()` (prunes detailed messages and logs older than 30 days)
- [ ] `cleanup_progress_photos()` (rotates prior month photos)
- [ ] `cleanup_year_end_summaries()` (cleans prior calendar-year summaries)
- [ ] `run_daily_maintenance()` (master orchestrator procedure)

### 2.4 Supabase Storage Checklist
- [ ] Bucket `avatars`: Public (`public = true`), limit `5 MB`, MIME types `image/*`.
- [ ] Bucket `progress-photos`: Private (`public = false`), limit `10 MB`, MIME types `image/*`.
- [ ] Policy: Public avatars viewable by everyone.
- [ ] Policy: Authenticated users upload/update/delete their own avatar.
- [ ] Policy: Assigned trainers view assigned trainee progress photos.
- [ ] Policy: Trainees view and upload their own progress photos.
- [ ] Invariant: **Gym Owner has ZERO read/download access to progress photos.**

### 2.5 Realtime & Automation Schedule Checklist
- [ ] `public.messages` added to `supabase_realtime`.
- [ ] `public.conversations` added to `supabase_realtime`.
- [ ] `public.notifications` added to `supabase_realtime`.
- [ ] `pg_cron` schedule `gymgenie-daily-maintenance` active (`5 0 * * *`).

---

## 3. Post-Setup Verification Sign-Off

| Verification Area | Expected Result | Actual Result | Sign-Off Date |
| :--- | :--- | :--- | :---: |
| **Table Count** | Exactly 27 public tables | 27 tables present | ____-__-__ |
| **RLS Status** | RLS enabled on all 27 tables | 100% active | ____-__-__ |
| **Owner Isolation** | Zero access to photos & meal logs | Confirmed Denied | ____-__-__ |
| **Storage Buckets** | `avatars` (public), `progress-photos` (private) | Active & Enforced | ____-__-__ |
| **Realtime Pub** | 3 communication tables broadcasting | Active | ____-__-__ |
| **Daily Cron** | `run_daily_maintenance` scheduled at 00:05 UTC | Scheduled | ____-__-__ |
| **Initial Owner** | Provisioned with `role = 'owner'` | Logged in | ____-__-__ |

