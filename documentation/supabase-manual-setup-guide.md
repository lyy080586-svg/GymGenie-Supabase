# GymGenie — Step-by-Step Manual Supabase Setup Guide

**Document Version:** 1.0.0  
**Target User:** Gym Administrator / Database Operator configuring a new Supabase Project  
**Estimated Time:** 15–20 minutes  
**Prerequisites:** A free or pro account on [supabase.com](https://supabase.com)

---

## Overview

This guide provides an exact, step-by-step walkthrough to manually set up your Supabase backend for GymGenie using the **Supabase Dashboard** and **SQL Editor**. 

> [!NOTE]
> Complex schemas with 27 tables, cross-table Row Level Security policies, and trigger functions should **always be executed via the SQL Editor** using the provided migration scripts rather than created manually one-by-one in the Table Editor. This guarantees 100% schema consistency.

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                       MANUAL SETUP SEQUENCE                                 │
├──────┬──────────────────────────────────────────┬───────────────────────────┤
│ STEP │ ACTION                                   │ CONSOLE LOCATION          │
├──────┼──────────────────────────────────────────┼───────────────────────────┤
│ 1    │ Create New Project                       │ Supabase Home             │
│ 2    │ Configure Authentication Settings        │ Authentication -> Config  │
│ 3    │ Execute Database Migrations (1, 2, 3)    │ SQL Editor                │
│ 4    │ Verify Storage Buckets & Policies        │ Storage Dashboard         │
│ 5    │ Enable Realtime Publication              │ SQL Editor                │
│ 6    │ Configure Scheduled Maintenance (pg_cron)│ SQL Editor                │
│ 7    │ Provision Initial Gym Owner Account      │ Auth Dashboard + SQL      │
│ 8    │ Configure Environment Variables          │ Project Settings -> API   │
│ 9    │ Verify Connection & Start Application    │ Terminal & Browser        │
└──────┴──────────────────────────────────────────┴───────────────────────────┘
```

---

## Step 1: Create Your Supabase Project

1. Log in to [https://supabase.com](https://supabase.com) and click **"New project"**.
2. Select your Organization.
3. Configure project details:
   - **Name:** `GymGenie` (or your gym's name).
   - **Database Password:** Enter a strong password and save it securely.
   - **Region:** Choose the region geographically closest to your gym (e.g. `Frankfurt (eu-central-1)` or `London (eu-west-2)`).
   - **Pricing Plan:** Free or Pro.
4. Click **"Create new project"** and wait ~2 minutes for PostgreSQL provisioning to complete.

---

## Step 2: Configure Supabase Authentication

GymGenie does not permit public self-registration (SRS Section 3.1). All accounts are created by the Gym Owner.

1. In the left navigation menu, click **Authentication** (person icon).
2. Go to **Configuration** -> **Providers** -> **Email**:
   - Ensure **"Enable Email provider"** is toggled **ON**.
   - Ensure **"Confirm email"** is configured:
     - *For Production:* Toggle ON and configure custom SMTP (SendGrid, Resend, or AWS SES).
     - *For Initial Testing:* Toggle OFF (auto-confirms new users immediately).
3. Go to **Configuration** -> **Sign In / Up**:
   - **"Allow new users to sign up"**: Toggle **OFF** (disables open public signups).
   - Minimum password length: Recommended `8` characters.

---

## Step 3: Execute Database Migrations via SQL Editor

In the left menu, click **SQL Editor** (terminal icon `>_`).

### Step 3.1: Run Migration 1 (`00001_initial_schema.sql`)
1. Click **"New query"** in the top left.
2. Open [`supabase/migrations/00001_initial_schema.sql`](../supabase/migrations/00001_initial_schema.sql) on your computer.
3. Copy the entire file content and paste it into the Supabase SQL Editor.
4. Click **"Run"** (green button or press `Ctrl + Enter`).
5. *Expected result:* `Success. No rows returned`. All 27 tables, helper functions, and RLS policies are now active.

### Step 3.2: Run Migration 2 (`00002_automation_and_retention.sql`)
1. Click **"New query"**.
2. Open [`supabase/migrations/00002_automation_and_retention.sql`](../supabase/migrations/00002_automation_and_retention.sql).
3. Copy and paste into the SQL Editor.
4. Click **"Run"**.
5. *Expected result:* `Success. No rows returned`. All 7 stored procedures and the `run_daily_maintenance()` RPC are compiled.

### Step 3.3: Run Migration 3 (`00003_storage_policies.sql`)
1. Click **"New query"**.
2. Open [`supabase/migrations/00003_storage_policies.sql`](../supabase/migrations/00003_storage_policies.sql).
3. Copy and paste into the SQL Editor.
4. Click **"Run"**.
5. *Expected result:* `Success. No rows returned`. Storage buckets `avatars` and `progress-photos` are provisioned with RLS policies.

---

## Step 4: Verify Storage Buckets in the Dashboard

1. In the left menu, click **Storage** (folder icon).
2. Verify that two buckets are listed:
   - **`avatars`:** Should show a `Public` badge.
   - **`progress-photos`:** Should show a lock/private icon (not public).
3. Click on **`avatars`** -> **Configuration**:
   - File size limit: `5 MB`.
   - Allowed MIME types: `image/jpeg`, `image/png`, `image/webp`, `image/gif`.
4. Click on **`progress-photos`** -> **Configuration**:
   - File size limit: `10 MB`.
   - Allowed MIME types: `image/jpeg`, `image/png`, `image/webp`.

---

## Step 5: Enable Supabase Realtime

To enable live chat streaming and real-time in-app notification badges:

1. In the **SQL Editor**, click **"New query"**.
2. Paste and run:
   ```sql
   ALTER PUBLICATION supabase_realtime ADD TABLE public.messages;
   ALTER PUBLICATION supabase_realtime ADD TABLE public.conversations;
   ALTER PUBLICATION supabase_realtime ADD TABLE public.notifications;
   ```
3. Verify by running:
   ```sql
   SELECT tablename 
   FROM pg_publication_tables 
   WHERE pubname = 'supabase_realtime';
   ```
   *Expected output:* 3 rows (`messages`, `conversations`, `notifications`).

---

## Step 6: Configure Scheduled Maintenance (`pg_cron`)

SRS Section 10 requires automated daily execution of subscription deactivations, summary aggregations, 30-day message and log pruning, photo rotation, and year-end cleanup.

1. In the **SQL Editor**, run:
   ```sql
   -- 1. Enable the pg_cron extension
   CREATE EXTENSION IF NOT EXISTS pg_cron;

   -- 2. Schedule maintenance daily at 00:05 UTC
   SELECT cron.unschedule('gymgenie-daily-maintenance'); -- Safe re-run
   SELECT cron.schedule(
     'gymgenie-daily-maintenance',
     '5 0 * * *',
     'SELECT public.run_daily_maintenance();'
   );

   -- 3. Verify the cron job
   SELECT jobid, schedule, command, active, jobname 
   FROM cron.job 
   WHERE jobname = 'gymgenie-daily-maintenance';
   ```

---

## Step 7: Secure Initial Gym Owner Account Provisioning

Because open registration is disabled, provision the initial administrator account securely:

### Option A: Standard Dashboard + SQL Elevation (Recommended)
1. Go to **Authentication** -> **Users** -> Click **"Add user"** -> **"Create user"**.
2. Enter:
   - **Email:** `owner@yourgym.com`
   - **Password:** Enter a strong password.
   - **Auto Confirm User?:** Check YES.
3. Click **"Create user"**.
4. Now, open the **SQL Editor** and run this SQL query to assign the Owner role:
   ```sql
   -- Promote the newly created user to Gym Owner
   UPDATE public.profiles
   SET 
     role = 'owner',
     full_name = 'Gym Administrator',
     is_active = true
   WHERE email = 'owner@yourgym.com';

   -- Update Auth metadata
   UPDATE auth.users
   SET raw_user_meta_data = jsonb_build_object(
     'role', 'owner',
     'full_name', 'Gym Administrator'
   )
   WHERE email = 'owner@yourgym.com';

   -- Ensure preferences exist
   INSERT INTO public.user_preferences (id, language, theme)
   SELECT id, 'en', 'dark'
   FROM public.profiles
   WHERE email = 'owner@yourgym.com'
   ON CONFLICT (id) DO NOTHING;
   ```

### Option B: Optional Development Seed Data (For Testing)
If you want to test the application immediately with sample coaches, trainees, workouts, and food items:
1. Open [`supabase/seed.sql`](../supabase/seed.sql).
2. Copy and run the script in the **SQL Editor**.
3. This creates test accounts with password `Password123!`:
   - Owner: `owner@gymgenie.com`
   - Trainer: `trainer.alex@gymgenie.com`
   - Trainee: `trainee.john@gymgenie.com` (Mobile only)

---

## Step 8: Configure Environment Variables

1. In the Supabase Dashboard, click **Project Settings** (gear icon) -> **API**.
2. Under **Project URL**, copy the URL (e.g. `https://abcdefghijkl.supabase.co`).
3. Under **Project API keys**, copy the **`anon` / `public`** key.
4. In your GymGenie project folder on your local machine, create or update `.env.local`:
   ```env
   VITE_SUPABASE_URL=https://abcdefghijkl.supabase.co
   VITE_SUPABASE_ANON_KEY=eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9...
   ```
5. If deploying to **Vercel**, add these two variables in your Vercel Project Settings -> **Environment Variables**.

> [!CAUTION]
> NEVER copy or paste the `service_role` key into `.env.local` or frontend source code. The service role key bypasses Row Level Security.

---

## Step 9: Verify Application Connection

1. In your local terminal, run:
   ```bash
   cd d:/projects/GymGenie
   npm run dev
   ```
2. Open your browser at `http://localhost:5173`.
3. Log in with your Gym Owner credentials (`owner@yourgym.com`).
4. You will be redirected to the **Gym Overview** (`/owner/dashboard`).
5. Confirm that the dashboard loads stats without errors.

