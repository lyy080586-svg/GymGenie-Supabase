# GymGenie — Supabase Production & Testing Setup Guide

**Document Version:** 1.0.0  
**Target Architecture:** Supabase (PostgreSQL 15+, GoTrue Auth, Storage, Realtime, Edge Functions)  
**Security Level:** Production-Hardened Multi-Tenant (Single Gym Isolation)  
**Primary Roles Supported:** Gym Owner, Trainer (Trainees restricted to Mobile App)

---

## 1. Architecture Overview & Prerequisites

GymGenie leverages Supabase as its comprehensive Backend-as-a-Service. The web application communicates with Supabase through the public JavaScript client (`@supabase/supabase-js`), while scheduled maintenance and administrative tasks run via stored procedures (`SECURITY DEFINER`) or Supabase Edge Functions.

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                       GYMGENIE BACKEND ARCHITECTURE                         │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│  [ React 19 Frontend Web App (Owner / Trainer) ]                            │
│         │                                                                   │
│         ├────────► Supabase Auth (GoTrue) ──► JWT Validation                │
│         ├────────► PostgreSQL 15+ (RLS)   ──► 27 Tables & Foreign Keys       │
│         ├────────► Supabase Realtime      ──► WebSocket Message Streaming   │
│         └────────► Supabase Storage       ──► Avatars & Progress Photos     │
│                                                                             │
│  [ Automated Maintenance Engine ]                                           │
│         │                                                                   │
│         └────────► pg_cron / Edge Function ──► public.run_daily_maintenance │
│                         │                                                   │
│                         ├─► 1. Subscription Expirations & Deactivations     │
│                         ├─► 2. Pre-Deletion Monthly Summary Generator       │
│                         ├─► 3. 30-Day Detailed Log Pruning                  │
│                         ├─► 4. Progress Photo Rotation                      │
│                         └─► 5. Year-End Historical Cleanup                  │
└─────────────────────────────────────────────────────────────────────────────┘
```

### 1.1 Prerequisites
- A Supabase account and project created at [supabase.com](https://supabase.com).
- Project region selected close to the gym location (e.g., Frankfurt `eu-central-1` or Middle East).
- Supabase CLI installed locally (optional, for Edge Function deployment).
- **CRITICAL SECURITY RULE:** Never put the `SUPABASE_SERVICE_ROLE_KEY` in frontend `.env` files or client-side code. The web application requires *only* `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY`.

---

## 2. Migration Files & Execution Order

All database schemas, constraints, trigger functions, RLS policies, and retention jobs are organized into three SQL migration scripts located in `supabase/migrations/`:

| Migration File | Primary Responsibility | Dependencies |
| :--- | :--- | :--- |
| **`00001_initial_schema.sql`** | Extensions, Enums, 27 Tables, Indexes, RLS Policies, Helper Functions, Trigger Procedures. | None (Base Migration) |
| **`00002_automation_and_retention.sql`** | Scheduled batch processors, summary aggregators, 30-day data pruners, master `run_daily_maintenance()` RPC. | Depends on all 27 tables from `00001` |
| **`00003_storage_policies.sql`** | Storage buckets initialization (`avatars`, `progress-photos`) and storage-level RLS policies on `storage.objects`. | Depends on `is_owner()` and `is_trainer_of()` from `00001` |

### 2.1 Why the Execution Order Matters
1. **Migration `00001` must execute first:** It defines enum types (`user_role`, `subscription_status`, etc.), helper security functions (`is_owner`, `is_trainer_of`), and base tables (`profiles`, `subscriptions`, `workout_sessions`, `meal_logs`).
2. **Migration `00002` must execute second:** Stored procedures (`generate_monthly_workout_summaries`, `cleanup_detailed_logs`) reference foreign keys, table columns, and status enums defined in `00001`.
3. **Migration `00003` must execute third:** The storage policies enforce access restrictions that call `public.is_owner(auth.uid())` and `public.is_trainer_of(auth.uid(), trainee_id)`. If run before `00001`, the storage policies will fail to compile.

---

## 3. Step-by-Step SQL Migration Execution

Open the **Supabase Dashboard** -> **SQL Editor** -> **New query**, and execute the migrations in order:

### Step 3.1: Apply Initial Schema (`00001_initial_schema.sql`)
Paste and run the contents of [`supabase/migrations/00001_initial_schema.sql`](../supabase/migrations/00001_initial_schema.sql).

**Verification Query:**
```sql
-- Verify that all 27 tables and helper functions were created
SELECT table_name 
FROM information_schema.tables 
WHERE table_schema = 'public' 
ORDER BY table_name;
```
*Expected result:* 27 rows returned (`conversation_members`, `conversations`, `device_tokens`, `diet_meal_items`, `diet_plan_meals`, `diet_plans`, `exercises`, `foods`, `meal_logs`, `messages`, `monthly_nutrition_summaries`, `monthly_workout_summaries`, `notifications`, `profiles`, `progress_photos`, `subscription_history`, `subscriptions`, `trainee_profiles`, `trainer_assignments`, `trainer_profiles`, `user_preferences`, `workout_days`, `workout_exercise_logs`, `workout_plan_exercises`, `workout_plans`, `workout_sessions`, `workout_set_logs`).

### Step 3.2: Apply Automation & Data Retention (`00002_automation_and_retention.sql`)
Paste and run the contents of [`supabase/migrations/00002_automation_and_retention.sql`](../supabase/migrations/00002_automation_and_retention.sql).

**Verification Query:**
```sql
-- Verify retention functions exist
SELECT routine_name 
FROM information_schema.routines 
WHERE routine_schema = 'public' 
  AND routine_name IN (
    'process_subscription_expirations',
    'generate_monthly_workout_summaries',
    'generate_monthly_nutrition_summaries',
    'cleanup_detailed_logs',
    'cleanup_progress_photos',
    'cleanup_year_end_summaries',
    'run_daily_maintenance'
  );
```
*Expected result:* 7 rows returned.

### Step 3.3: Apply Storage Buckets & Policies (`00003_storage_policies.sql`)
Paste and run the contents of [`supabase/migrations/00003_storage_policies.sql`](../supabase/migrations/00003_storage_policies.sql).

**Verification Query:**
```sql
-- Check storage buckets and policy configuration
SELECT id, name, public, file_size_limit, allowed_mime_types 
FROM storage.buckets 
WHERE id IN ('avatars', 'progress-photos');
```
*Expected result:*
- `avatars`: `public = true`, limit = 5,242,880 bytes (5MB).
- `progress-photos`: `public = false`, limit = 10,485,760 bytes (10MB).

---

## 4. Storage Bucket Configuration & Access Policy Verification

The GymGenie security architecture dictates strict separation between public media, trainer-trainee private photos, and gym ownership:

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                        STORAGE ACCESS CONTROL MATRIX                        │
├─────────────────┬───────────┬──────────────┬──────────────┬─────────────────┤
│ BUCKET          │ VISIBILITY│ TRAINEE      │ TRAINER      │ GYM OWNER       │
├─────────────────┼───────────┼──────────────┼──────────────┼─────────────────┤
│ avatars         │ Public    │ Read/Upload  │ Read/Upload  │ Read/Upload     │
├─────────────────┼───────────┼──────────────┼──────────────┼─────────────────┤
│ progress-photos │ Private   │ Read/Upload  │ Assigned     │ STRICT ACCESS   │
│                 │           │ (Own Only)   │ Trainer Only │ DENIED (403)    │
└─────────────────┴───────────┴──────────────┴──────────────┴─────────────────┘
```

### 4.1 Verifying Progress Photos Security in Storage
In Supabase SQL Editor, verify that the storage policy explicitly rejects the Gym Owner:
```sql
SELECT policyname, permissive, roles, cmd, qual, with_check 
FROM pg_policies 
WHERE tablename = 'objects' AND schemaname = 'storage';
```
Look for `Assigned trainers can view trainee progress photos`:
- The policy definition must include `AND NOT public.is_owner(auth.uid())` and `AND public.is_trainer_of(auth.uid(), ...)`.
- This ensures that even if an Owner invokes direct Supabase Storage REST calls with their authenticated JWT, storage returns `403 Forbidden` / 0 results.

---

## 5. Supabase Realtime Publication Configuration

To enable instant message delivery and live in-app notification badges, Postgres Changes must be broadcast over Supabase Realtime WebSockets.

### 5.1 Enable Realtime for Required Tables
Run the following SQL snippet in the Supabase SQL Editor:
```sql
-- Add communication and notification tables to Realtime publication
ALTER PUBLICATION supabase_realtime ADD TABLE public.messages;
ALTER PUBLICATION supabase_realtime ADD TABLE public.conversations;
ALTER PUBLICATION supabase_realtime ADD TABLE public.notifications;
```

### 5.2 Verification Query
```sql
SELECT tablename 
FROM pg_publication_tables 
WHERE pubname = 'supabase_realtime' 
  AND tablename IN ('messages', 'conversations', 'notifications');
```
*Expected result:* 3 rows returned.

---

## 6. Scheduled Backend Maintenance Configuration

SRS Section 10 requires daily execution of subscription deactivations, summary aggregations, 30-day message and log pruning, photo rotation, and year-end summary cleanup.

### Option A: Native Supabase `pg_cron` (Recommended)
Supabase includes the `pg_cron` extension. Run the following snippet in the SQL Editor to schedule daily execution at **00:05 UTC**:

```sql
-- 1. Enable pg_cron extension
CREATE EXTENSION IF NOT EXISTS pg_cron;

-- 2. Schedule the master maintenance procedure to run daily at 00:05 UTC
SELECT cron.unschedule('gymgenie-daily-maintenance'); -- Safe re-run
SELECT cron.schedule(
  'gymgenie-daily-maintenance',
  '5 0 * * *',
  'SELECT public.run_daily_maintenance();'
);

-- 3. Verify the cron schedule
SELECT jobid, schedule, command, active, jobname 
FROM cron.job 
WHERE jobname = 'gymgenie-daily-maintenance';
```

### Option B: Supabase Edge Function Runner
If `pg_cron` is not available on your Supabase plan, deploy the provided Edge Function in [`supabase/functions/scheduled-maintenance/index.ts`](../supabase/functions/scheduled-maintenance/index.ts):

1. **Deploy the Function using Supabase CLI:**
   ```bash
   supabase functions deploy scheduled-maintenance --no-verify-jwt
   ```
2. **Set Edge Function Secret:**
   ```bash
   supabase secrets set CRON_SECRET=your_super_secret_cron_token_12345
   ```
3. **Trigger via External Scheduler (GitHub Actions, Vercel Cron, or EasyCron):**
   ```bash
   curl -X POST https://<your-project-id>.supabase.co/functions/v1/scheduled-maintenance \
     -H "Authorization: Bearer your_super_secret_cron_token_12345" \
     -H "Content-Type: application/json"
   ```

### 6.1 Manual Verification Query
To test the automation procedure immediately without waiting for the cron timer:
```sql
SELECT public.run_daily_maintenance();
```
*Expected JSON Output:*
```json
{
  "status": "success",
  "timestamp": "2026-10-31T21:50:00Z",
  "expired_subscriptions": 0,
  "workout_summaries_updated": 0,
  "nutrition_summaries_updated": 0,
  "deleted_messages": 0,
  "deleted_meal_logs": 0,
  "deleted_workout_logs": 0,
  "rotated_progress_photos": 0,
  "pruned_previous_year_workout_summaries": 0,
  "pruned_previous_year_nutrition_summaries": 0
}
```

---

## 7. Secure Initial Gym Owner Account Provisioning

Because GymGenie disables public registration, the initial **Gym Owner** account must be provisioned directly.

Execute this idempotent SQL block in the **Supabase SQL Editor**. Replace the email and password with your desired credentials:

```sql
-- =============================================================================
-- Secure Gym Owner Provisioning Script
-- =============================================================================
DO $$
DECLARE
  v_owner_id UUID := gen_random_uuid();
  v_owner_email TEXT := 'owner@gymgenie.com';       -- Set your Owner Email
  v_owner_pass  TEXT := 'ChangeMeImmediately123!';  -- Set your Temporary Password
  v_owner_name  TEXT := 'Gym Administrator';
BEGIN
  -- 1. Create auth user in auth.users if not already registered
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE email = v_owner_email) THEN
    INSERT INTO auth.users (
      instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
      confirmation_token, email_change, email_change_token_new, recovery_token
    ) VALUES (
      '00000000-0000-0000-0000-000000000000',
      v_owner_id,
      'authenticated',
      'authenticated',
      v_owner_email,
      crypt(v_owner_pass, gen_salt('bf')),
      now(),
      '{"provider":"email","providers":["email"]}'::jsonb,
      jsonb_build_object('role', 'owner', 'full_name', v_owner_name),
      now(), now(), '', '', '', ''
    );
  ELSE
    SELECT id INTO v_owner_id FROM auth.users WHERE email = v_owner_email;
    UPDATE auth.users 
    SET raw_user_meta_data = jsonb_build_object('role', 'owner', 'full_name', v_owner_name)
    WHERE id = v_owner_id;
  END IF;

  -- 2. Upsert profile with owner role
  INSERT INTO public.profiles (id, email, full_name, role, is_active)
  VALUES (v_owner_id, v_owner_email, v_owner_name, 'owner', true)
  ON CONFLICT (id) DO UPDATE SET
    role = 'owner',
    full_name = EXCLUDED.full_name,
    is_active = true;

  -- 3. Initialize owner preferences
  INSERT INTO public.user_preferences (id, language, theme)
  VALUES (v_owner_id, 'en', 'dark')
  ON CONFLICT (id) DO NOTHING;

  RAISE NOTICE 'SUCCESS: Initial Gym Owner provisioned with email: %', v_owner_email;
END $$;
```

---

## 8. Database Seeding for Testing and Verification

To seed the database with representative test accounts, exercises, foods, active subscriptions, and workout/nutrition plans for testing:

1. Open [`supabase/seed.sql`](../supabase/seed.sql).
2. Copy and execute the script in the Supabase SQL Editor.
3. This provisions:
   - **Gym Owner:** `owner@gymgenie.com` (Password: `Password123!`)
   - **Trainer 1:** `trainer.alex@gymgenie.com` (Password: `Password123!`)
   - **Trainer 2:** `trainer.sarah@gymgenie.com` (Password: `Password123!`)
   - **Trainee 1:** `trainee.john@gymgenie.com` (Password: `Password123!`) — Mobile User assigned to Alex.
   - **Trainee 2:** `trainee.jane@gymgenie.com` (Password: `Password123!`) — Mobile User assigned to Sarah.
   - 5 standard compound/isolation exercises in `public.exercises`.
   - 5 calibrated foods in `public.foods`.
   - 1 active workout plan and 1 active diet plan for John Doe.
   - 1 initial message thread and sample system notifications.

---

## 9. Environment Variables Configuration

Create a `.env.local` file in the project root:

```env
# =============================================================================
# GymGenie Frontend Environment Configuration
# =============================================================================
VITE_SUPABASE_URL=https://<your-supabase-project-id>.supabase.co
VITE_SUPABASE_ANON_KEY=<your-supabase-public-anon-key>
```

### Retrieving Credentials from Supabase Dashboard
1. Go to **Project Settings** -> **API**.
2. Copy **Project URL** into `VITE_SUPABASE_URL`.
3. Copy **Project API keys -> `anon` / `public`** into `VITE_SUPABASE_ANON_KEY`.

---

## 10. Migration Conflict Resolution & Troubleshooting Guide

### Issue 1: "relation storage.buckets does not exist"
- **Cause:** Running migration `00003` before Supabase Storage has initialized.
- **Solution:** In the Supabase Dashboard, click on **Storage** once to ensure the storage schema is created, or execute migration `00001` and `00002` first.

### Issue 2: "policy ... already exists"
- **Cause:** Re-running a migration without dropping existing policies.
- **Solution:** All policies in `00003_storage_policies.sql` have been updated with `DROP POLICY IF EXISTS ... ON storage.objects;` before `CREATE POLICY`. For `00001`, run on a clean database or drop policies prior to re-execution.

### Issue 3: "Access denied: Users cannot modify their own roles"
- **Cause:** Trigger `prevent_role_modification()` previously blocked role updates when `auth.uid()` was NULL.
- **Solution:** Fixed in `00001_initial_schema.sql` (Line 658) with `IF auth.uid() IS NOT NULL AND NOT public.is_owner(auth.uid()) THEN`. Database administrators in SQL Editor (where `auth.uid()` is null) can now execute role assignments without errors.

### Issue 4: Real-time Messages Not Received in Chat
- **Cause:** Table not added to `supabase_realtime` publication.
- **Solution:** Execute `ALTER PUBLICATION supabase_realtime ADD TABLE public.messages;` in SQL Editor.

