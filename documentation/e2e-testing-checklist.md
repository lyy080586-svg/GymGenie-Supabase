# GymGenie Web Application — End-to-End Testing Checklist & Execution Runbook

**Document Version:** 1.0.0  
**Testing Scope:** GymGenie Web Application (Single-Gym SaaS)  
**Roles Tested:** Gym Owner, Trainer (Trainee Web Rejection Verification)  
**Prerequisites:** Database populated via `00001`, `00002`, `00003` migrations and `supabase/seed.sql`.

---

## 1. Test Environment & Account Credentials

All test scenarios in this checklist utilize the standardized accounts provisioned by [`supabase/seed.sql`](../supabase/seed.sql):

| Role | Account Name | Email | Password | Assigned Scope / Permissions |
| :--- | :--- | :--- | :--- | :--- |
| **Gym Owner** | Marcus Stone | `owner@gymgenie.com` | `Password123!` | Full administrative access across the gym. Blocked from progress photos and raw meal logs. |
| **Trainer 1** | Coach Alex Rivera | `trainer.alex@gymgenie.com` | `Password123!` | Assigned to Trainee John Doe. Can manage workouts, diets, and view progress photos for John only. |
| **Trainer 2** | Coach Sarah Jenkins | `trainer.sarah@gymgenie.com` | `Password123!` | Assigned to Trainee Jane Smith. Isolated from John Doe. |
| **Trainee 1** | John Doe | `trainee.john@gymgenie.com` | `Password123!` | Mobile user only. Strictly denied login to the Web Application. |
| **Trainee 2** | Jane Smith | `trainee.jane@gymgenie.com` | `Password123!` | Mobile user only. Strictly denied login to the Web Application. |

---

## 2. Test Execution Matrix

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                       E2E TEST SCENARIO SUMMARY                             │
├────────────────────┬────────────────────────────────────────────────────────┤
│ SUITE              │ OBJECTIVE                                              │
├────────────────────┼────────────────────────────────────────────────────────┤
│ Suite 1: AUTH      │ Authentication, session persistence, role routing,     │
│                    │ deactivated account blocking, trainee web rejection.   │
├────────────────────┼────────────────────────────────────────────────────────┤
│ Suite 2: OWNER     │ Owner dashboard, trainer CRUD, trainee registration,   │
│                    │ subscription lifecycle, exercise & food libraries.     │
├────────────────────┼────────────────────────────────────────────────────────┤
│ Suite 3: TRAINER   │ Trainer dashboard, assigned trainee drawer, workout    │
│                    │ plan builder, diet plan builder, performance reviews.  │
├────────────────────┼────────────────────────────────────────────────────────┤
│ Suite 4: SECURITY  │ Red-team isolation checks: Owner denied photos & meal  │
│                    │ logs; trainer cross-tenant isolation; role elevation.  │
├────────────────────┼────────────────────────────────────────────────────────┤
│ Suite 5: REALTIME  │ 1-on-1 and group chat streaming, in-app notifications. │
├────────────────────┼────────────────────────────────────────────────────────┤
│ Suite 6: UI / I18N │ Arabic RTL, English LTR, Dark Mode, Light Mode.        │
├────────────────────┼────────────────────────────────────────────────────────┤
│ Suite 7: RETENTION │ Automated expirations, summary calculations, 30-day    │
│                    │ pruning, photo rotation, year-end summary cleanup.     │
└────────────────────┴────────────────────────────────────────────────────────┘
```

---

## Suite 1: Authentication & Access Control

### [ ] TC-AUTH-01: Gym Owner Login & Navigation Redirection
- **Preconditions:** Owner account provisioned in `auth.users` and `profiles`.
- **Steps:**
  1. Navigate to `/login`.
  2. Enter Email: `owner@gymgenie.com`, Password: `Password123!`.
  3. Click **Log In**.
- **Expected UI Behavior:**
  - Spinner displays briefly with *"Logging in..."*.
  - User is immediately redirected to `/owner/dashboard`.
  - Topbar displays `"Marcus Stone (Owner)"` and Owner badge.
  - Sidebar contains Owner navigation links: Dashboard, Trainers, Trainees, Subscriptions, Exercise Library, Food Library, Messages, Reports, Notifications, Settings.
- **Database Verification:**
  ```sql
  SELECT id, email, role, is_active FROM public.profiles WHERE email = 'owner@gymgenie.com';
  ```
  *Result:* `role = 'owner'`, `is_active = true`.

---

### [ ] TC-AUTH-02: Trainer Login & Navigation Redirection
- **Preconditions:** Trainer Alex account provisioned.
- **Steps:**
  1. Open an incognito browser window or log out.
  2. Navigate to `/login`.
  3. Enter Email: `trainer.alex@gymgenie.com`, Password: `Password123!`.
  4. Click **Log In**.
- **Expected UI Behavior:**
  - Redirected to `/trainer/dashboard`.
  - Topbar displays `"Coach Alex Rivera"` with Trainer badge.
  - Sidebar displays Trainer navigation: Dashboard, My Trainees, Workout Plans, Nutrition Plans, Exercise Library, Food Library, Performance, Progress Photos, Messages, Notifications, Settings.
- **Database Verification:**
  ```sql
  SELECT id, email, role, is_active FROM public.profiles WHERE email = 'trainer.alex@gymgenie.com';
  ```
  *Result:* `role = 'trainer'`, `is_active = true`.

---

### [ ] TC-AUTH-03: Trainee Web Access Rejection (SRS Section 1.2)
- **Preconditions:** Trainee John Doe account provisioned.
- **Steps:**
  1. Navigate to `/login`.
  2. Enter Email: `trainee.john@gymgenie.com`, Password: `Password123!`.
  3. Click **Log In**.
- **Expected UI Behavior:**
  - Login fails immediately.
  - Auth session is terminated (`signOut` called).
  - Prominent alert displayed: *"Trainees can only access the system via the GymGenie Mobile App."*
  - User remains on `/login` and cannot enter any dashboard route.
- **Direct Route Bypass Test:**
  - Manually type `http://localhost:5173/trainer/dashboard` or `/owner/dashboard` in the address bar.
  - User is immediately intercepted by `ProtectedRoute` and redirected to `/login?error=trainee_web_access_denied`.

---

### [ ] TC-AUTH-04: Deactivated Account Access Denial (SRS Section 2.2)
- **Preconditions:** Deactivate Trainer Sarah Jenkins in database:
  ```sql
  UPDATE public.profiles SET is_active = false WHERE email = 'trainer.sarah@gymgenie.com';
  ```
- **Steps:**
  1. Navigate to `/login`.
  2. Enter Email: `trainer.sarah@gymgenie.com`, Password: `Password123!`.
  3. Click **Log In**.
- **Expected UI Behavior:**
  - Login is rejected.
  - Error banner displays: *"Your account is currently deactivated. Please contact the Gym Owner."*
- **Cleanup:**
  ```sql
  UPDATE public.profiles SET is_active = true WHERE email = 'trainer.sarah@gymgenie.com';
  ```

---

### [ ] TC-AUTH-05: Cross-Role Route Protection
- **Preconditions:** Logged in as Trainer Alex Rivera.
- **Steps:**
  1. Manually type `http://localhost:5173/owner/subscriptions` in browser address bar.
  2. Press Enter.
- **Expected UI Behavior:**
  - `ProtectedRoute` detects that user role (`trainer`) does not match `allowedRoles: ['owner']`.
  - Automatically redirects user back to `/trainer/dashboard`.
  - Access to Owner management interface is completely blocked.

---

### [ ] TC-AUTH-06: Direct Role Elevation Prevention (Database Trigger Check)
- **Preconditions:** Authenticated as Trainer Alex Rivera.
- **Steps:**
  1. From browser developer tools console, attempt direct role update:
     ```javascript
     const { data, error } = await supabase.from('profiles').update({ role: 'owner' }).eq('id', (await supabase.auth.getUser()).data.user.id);
     console.log(error);
     ```
- **Expected Behavior:**
  - Update fails with PostgreSQL exception:
    `"Access denied: Users cannot modify their own roles."`
  - Profile role remains strictly `'trainer'`.

---

## Suite 2: Gym Owner Core Workflows

### [ ] TC-OWN-01: Trainer Management (CRUD & Activation)
- **Preconditions:** Logged in as Gym Owner.
- **Steps:**
  1. Navigate to `/owner/trainers`.
  2. Click **+ Add Trainer**.
  3. Fill in form:
     - Name: `Coach David Miller`
     - Email: `trainer.david@gymgenie.com`
     - Phone: `+1-555-0109`
     - Specialization: `Olympic Weightlifting`
     - Bio: `National level weightlifting coach.`
  4. Submit modal.
- **Expected UI Behavior:**
  - Success toast: *"Trainer created successfully"*.
  - Coach David Miller appears in the table with Status `Active` and 0 assigned trainees.
- **Deactivation Test:**
  - Click **Deactivate** on Coach David Miller.
  - Confirm dialog.
  - Badge switches to `Inactive` (rose red).
- **Database Verification:**
  ```sql
  SELECT p.email, p.full_name, p.is_active, tp.specialization 
  FROM public.profiles p 
  JOIN public.trainer_profiles tp ON tp.id = p.id 
  WHERE p.email = 'trainer.david@gymgenie.com';
  ```

---

### [ ] TC-OWN-02: Trainee Registration & Initial Subscription
- **Preconditions:** Logged in as Gym Owner.
- **Steps:**
  1. Navigate to `/owner/trainees`.
  2. Click **+ Add Trainee**.
  3. Enter information:
     - Full Name: `Michael Green`
     - Email: `trainee.mike@gymgenie.com`
     - Phone: `+1-555-0215`
     - Assigned Trainer: Select `Coach Alex Rivera`.
     - Date of Birth: `1992-04-10`
     - Height: `178` cm, Weight: `80` kg
     - Goal: `Hypertrophy and conditioning`
     - Medical Notes: `Mild asthma in cold weather`
  4. Submit modal.
- **Expected UI Behavior:**
  - Success toast: *"Trainee registered successfully with active subscription"*.
  - Michael Green appears in the table with Status `Active` and assigned trainer `Coach Alex Rivera`.
- **Database Verification:**
  ```sql
  SELECT p.full_name, ta.trainer_id, s.status, s.end_date 
  FROM public.profiles p 
  JOIN public.trainer_assignments ta ON ta.trainee_id = p.id 
  JOIN public.subscriptions s ON s.trainee_id = p.id 
  WHERE p.email = 'trainee.mike@gymgenie.com';
  ```
  *Result:* Assignment linked to Alex Rivera; Subscription status = `'active'` ending 30 days from now.

---

### [ ] TC-OWN-03: Subscription Lifecycle (Pause, Resume, Renew, Cancel)
- **Preconditions:** Logged in as Gym Owner, navigate to `/owner/subscriptions`.
- **Test 3A: Pause Subscription:**
  1. Locate Michael Green's subscription.
  2. Click **Pause**.
  3. Read confirmation: *"Are you sure you want to pause this subscription? The end date will not extend automatically."* (SRS Section 4.3).
  4. Confirm pause.
  - **Expected:** Status badge switches to `Paused` (amber). Audit history records action `'paused'`.
- **Test 3B: Resume Subscription:**
  1. Click **Resume**.
  - **Expected:** Status badge switches back to `Active`.
- **Test 3C: Renew Subscription:**
  1. Click **Renew (30 Days)**.
  - **Expected:** End date is incremented by 30 days from previous end date. Audit history records `'renewed'`.
- **Test 3D: Cancel Subscription:**
  1. Click **Cancel**. Confirm modal.
  - **Expected:** Status switches to `Cancelled`. Trainee account is deactivated.
- **Database Verification:**
  ```sql
  SELECT sh.action, sh.previous_status, sh.new_status, sh.created_at 
  FROM public.subscription_history sh 
  ORDER BY sh.created_at DESC LIMIT 4;
  ```

---

### [ ] TC-OWN-04: Exercise Library Management
- **Preconditions:** Logged in as Gym Owner, navigate to `/owner/exercises`.
- **Steps:**
  1. Click **+ Add Exercise**.
  2. Enter:
     - Name: `Incline Dumbbell Press`
     - Target Muscles: `Upper Pectorals, Anterior Deltoids`
     - Video URL: `https://www.youtube.com/watch?v=8iPEnn-ltC8`
     - Image URL: `https://images.unsplash.com/photo-1583454110551-21f2fa2afe61?w=600`
  3. Submit.
- **Expected UI Behavior:**
  - Card appears with video preview button and image thumbnail.
  - Clicking **Watch Video** loads the video preview.
- **Database Verification:**
  ```sql
  SELECT name, video_url, created_by FROM public.exercises WHERE name = 'Incline Dumbbell Press';
  ```

---

### [ ] TC-OWN-05: Food Library Management (Per 100g Nutrition)
- **Preconditions:** Logged in as Gym Owner, navigate to `/owner/foods`.
- **Steps:**
  1. Click **+ Add Food**.
  2. Enter:
     - Name: `Salmon Fillet (Baked)`
     - Calories per 100g: `208`
     - Protein per 100g: `20.4`
     - Carbs per 100g: `0.0`
     - Description: `Rich in omega-3 fatty acids`
  3. Save item.
- **Expected UI Behavior:**
  - Food card displays nutritional breakdown tags: `208 kcal`, `20.4g P`, `0g C`.
- **Database Verification:**
  ```sql
  SELECT name, calories_per_100g, protein_per_100g, carbs_per_100g 
  FROM public.foods WHERE name = 'Salmon Fillet (Baked)';
  ```

---

### [ ] TC-OWN-06: Operational Reports & Workload Inspection
- **Preconditions:** Logged in as Gym Owner.
- **Steps:**
  1. Navigate to `/owner/reports`.
  2. Review Trainee Retention Health area chart.
  3. Review Trainer Workload Distribution bar chart.
  4. Click **Export CSV Report**.
- **Expected UI Behavior:**
  - Browser initiates download of `gymgenie-operational-report-YYYY-MM-DD.csv`.
  - CSV contains columns: `Trainee Name`, `Email`, `Assigned Trainer`, `Subscription Status`, `Start Date`, `End Date`.

---

## Suite 3: Trainer Core Workflows

### [ ] TC-TRN-01: Assigned Trainees Drawer Inspection
- **Preconditions:** Logged in as Trainer Alex Rivera.
- **Steps:**
  1. Navigate to `/trainer/trainees`.
  2. Verify that **John Doe** appears in the list.
  3. Click **View Details** on John Doe.
- **Expected UI Behavior:**
  - Slide-over drawer opens displaying 5 tabs:
    - *Overview:* Shows height (182 cm), weight (84.5 kg), goal, medical notes (*"Minor right shoulder impingement..."*).
    - *Workout Plans:* Lists `Hypertrophy Phase 1: Upper/Lower Split`.
    - *Nutrition Plans:* Lists `Lean Bulk 2800 kcal Protocol`.
    - *Performance:* Displays 30-day session adherence and summary cards.
    - *Progress Photos:* Shows Before/After photos for the active month.

---

### [ ] TC-TRN-02: Trainer Cross-Trainee Isolation Check
- **Preconditions:** Logged in as Trainer Alex Rivera.
- **Steps:**
  1. Inspect the trainees list on `/trainer/trainees`.
- **Expected UI Behavior:**
  - **Jane Smith** (assigned to Coach Sarah Jenkins) MUST NOT appear in Alex's list.
  - Alex can only see trainees assigned to him in `trainer_assignments`.
- **Direct Database RLS Check:**
  ```sql
  -- As Trainer Alex (auth.uid = '22222222-2222-2222-2222-222222222222')
  SELECT * FROM public.trainee_profiles WHERE id = '55555555-5555-5555-5555-555555555555';
  ```
  *Expected result:* 0 rows returned (Jane Smith profile access blocked by RLS).

---

### [ ] TC-TRN-03: Workout Plan Builder
- **Preconditions:** Logged in as Trainer Alex Rivera.
- **Steps:**
  1. Navigate to `/trainer/workout-plans`.
  2. Click **Create Workout Plan**.
  3. Enter Plan Name: `Strength & Hypertrophy Phase 2`.
  4. Select Trainee: `John Doe`.
  5. Select Duration: `Weekly`.
  6. Under Workout Days, click **Add Day**:
     - Day Title: `Day 1: Leg Hypertrophy`
     - Click **Add Exercise**:
       - Select `Barbell Back Squat`, Sets: `4`, Reps: `10`, Rest: `90s`.
  7. Click **Save & Publish Plan**.
- **Expected UI Behavior:**
  - Success notification: *"Workout plan published successfully"*.
  - Plan appears in workout plans list for John Doe.
- **Database Verification:**
  ```sql
  SELECT wp.name, wd.name as day_name, wpe.target_sets, wpe.target_repetitions 
  FROM public.workout_plans wp 
  JOIN public.workout_days wd ON wd.workout_plan_id = wp.id 
  JOIN public.workout_plan_exercises wpe ON wpe.workout_day_id = wd.id 
  WHERE wp.name = 'Strength & Hypertrophy Phase 2';
  ```

---

### [ ] TC-TRN-04: Nutrition Plan Builder & Macro Calculation
- **Preconditions:** Logged in as Trainer Alex Rivera.
- **Steps:**
  1. Navigate to `/trainer/nutrition-plans`.
  2. Click **Create Nutrition Plan**.
  3. Plan Title: `Cutting Protocol 2200 kcal`.
  4. Select Trainee: `John Doe`.
  5. Enter Targets: Calories `2200`, Protein `190g`, Carbs `200g`.
  6. Click **Add Meal**:
     - Meal Name: `Meal 1: Breakfast`
     - Click **Add Food Item**:
       - Select `Whole Eggs (Cooked)`, Quantity: `150` grams.
       - Select `Rolled Oats`, Quantity: `80` grams.
  7. Inspect client-side macro calculation:
     - Eggs (150g): 232.5 kcal, 19.5g P, 1.65g C.
     - Oats (80g): 311.2 kcal, 13.52g P, 53.04g C.
     - Total Meal 1: ~543.7 kcal, ~33.0g P, ~54.7g C.
  8. Click **Save & Publish Diet Plan**.
- **Expected UI Behavior:**
  - Diet plan is published and assigned to John Doe.
- **Database Verification:**
  ```sql
  SELECT dp.name, dpm.name as meal_name, f.name as food_name, dmi.quantity_grams 
  FROM public.diet_plans dp 
  JOIN public.diet_plan_meals dpm ON dpm.diet_plan_id = dp.id 
  JOIN public.diet_meal_items dmi ON dmi.diet_meal_id = dpm.id 
  JOIN public.foods f ON f.id = dmi.food_id 
  WHERE dp.name = 'Cutting Protocol 2200 kcal';
  ```

---

## Suite 4: Security & Privacy Penetration / Isolation (Red Team Tests)

### [ ] TC-SEC-01: Gym Owner Progress Photo Isolation (SRS Section 9.2)
- **Preconditions:** Logged in as Gym Owner Marcus Stone.
- **Objective:** Verify that the Gym Owner has ZERO access to trainee progress photos.
- **Test 4A: UI Navigation Check:**
  - Inspect the Owner sidebar: `"Progress Photos"` does not exist in Owner navigation.
  - Manually attempt to navigate to `/owner/progress-photos` or `/trainer/progress-photos`.
  - **Expected:** Redirected back to `/owner/dashboard`.
- **Test 4B: Direct Database API Query (Browser Console):**
  ```javascript
  const { data, error } = await supabase.from('progress_photos').select('*');
  console.log('Progress photos for owner:', data);
  ```
  - **Expected Result:** `data` is `[]` (empty array, 0 rows returned). RLS blocks all rows.
- **Test 4C: Direct Supabase Storage Query:**
  ```javascript
  const { data, error } = await supabase.storage.from('progress-photos').list('44444444-4444-4444-4444-444444444444');
  console.log('Storage files for owner:', data, error);
  ```
  - **Expected Result:** `error` returned with `403 Forbidden` or `data` empty. Storage RLS policy explicitly denies access via `NOT public.is_owner(auth.uid())`.

---

### [ ] TC-SEC-02: Gym Owner Raw Meal Logs Isolation (SRS Section 9.2)
- **Preconditions:** Logged in as Gym Owner Marcus Stone.
- **Objective:** Verify that the Owner cannot read raw daily food logs.
- **Direct Database Query:**
  ```javascript
  const { data, error } = await supabase.from('meal_logs').select('*');
  console.log('Meal logs for owner:', data);
  ```
- **Expected Result:**
  - `data` is `[]` (0 rows returned).
  - The Owner possesses no SELECT policy on `public.meal_logs`.
  - Owner can only view aggregated data via `public.monthly_nutrition_summaries`.

---

### [ ] TC-SEC-03: Cross-Trainer Progress Photo Isolation
- **Preconditions:** Logged in as Trainer Sarah Jenkins (assigned to Jane Smith).
- **Objective:** Attempt to view progress photos belonging to Trainee John Doe (assigned to Alex).
- **Direct Database Query (Browser Console):**
  ```javascript
  const { data } = await supabase.from('progress_photos').select('*').eq('trainee_id', '44444444-4444-4444-4444-444444444444');
  console.log('Sarah querying John photos:', data);
  ```
- **Expected Result:**
  - `data` is `[]`. RLS policy `progress_photos_trainer_select` enforces `is_trainer_of(auth.uid(), trainee_id)`. Because Sarah is not assigned to John, access is denied.

---

## Suite 5: Real-time Communication & Messaging

### [ ] TC-MSG-01: Direct Chat Between Trainer and Trainee
- **Preconditions:** Trainer Alex logged in in Window A; Trainee John logged in via Mobile App simulator or API client in Window B.
- **Steps:**
  1. In Window A, Trainer Alex navigates to `/trainer/messages`.
  2. Select conversation with **John Doe**.
  3. Type message: *"Remember to log your bodyweight this morning."*
  4. Press Enter.
- **Expected UI Behavior:**
  - Optimistic message appears immediately in Alex's thread.
  - Message persists to `public.messages`.
  - In Window B, message arrives in real time via Supabase Realtime WebSocket without refreshing.

---

### [ ] TC-MSG-02: Multi-Trainer Group Chat Created by Owner
- **Preconditions:** Logged in as Gym Owner Marcus Stone.
- **Steps:**
  1. Navigate to `/owner/messages`.
  2. Click **Create Group**.
  3. Group Name: `Coaching Staff Sync`.
  4. Select Members: Check `Coach Alex Rivera` and `Coach Sarah Jenkins`.
  5. Click **Create Group**.
  6. Send message: *"Staff meeting tomorrow at 9:00 AM."*
- **Expected UI Behavior:**
  - Group conversation created with type `group`.
  - Both Coach Alex and Coach Sarah receive the message in their messages inbox.
- **Database Verification:**
  ```sql
  SELECT c.id, c.type, cm.user_id 
  FROM public.conversations c 
  JOIN public.conversation_members cm ON cm.conversation_id = c.id 
  WHERE c.type = 'group';
  ```

---

## Suite 6: Localization (RTL / LTR) & Themes

### [ ] TC-UI-01: Arabic RTL Layout Switching
- **Steps:**
  1. Click language toggle in Topbar (or on `/login`).
  2. Select **العربية (Arabic)**.
- **Expected UI Behavior:**
  - Document element updates to `<html dir="rtl" lang="ar">`.
  - Sidebar immediately repositions to the **right side** of the viewport.
  - Main content shifts left.
  - Typography renders using Google Font **Cairo**.
  - All navigation labels, stat cards, and table headers render in Arabic:
    - `"لوحة التحكم"` (Dashboard)
    - `"المشتركون"` (Trainees)
    - `"الاشتراكات"` (Subscriptions)
  - Zero raw translation keys (`t('...')`) visible on the screen.

---

### [ ] TC-UI-02: Dark / Light Mode Toggle
- **Steps:**
  1. Click the Sun / Moon icon in the Topbar.
- **Expected UI Behavior:**
  - Toggles root CSS class `dark` on `<html>`.
  - Background smoothly transitions between deep slate (`#020617`) and crisp light surface (`#f8fafc`).
  - All cards, modal dialogs, and tables maintain high readability and proper WCAG contrast.
  - Preference persists after page refresh.

---

## Suite 7: Backend Automation & Data Retention (SRS Section 10)

### [ ] TC-AUT-01: Automated Subscription Expiration
- **Preconditions:** Create an active subscription with an end date in the past:
  ```sql
  INSERT INTO public.subscriptions (trainee_id, start_date, end_date, status, created_by)
  VALUES ('44444444-4444-4444-4444-444444444444', CURRENT_DATE - 40, CURRENT_DATE - 1, 'active', '11111111-1111-1111-1111-111111111111');
  ```
- **Steps:**
  1. Execute in SQL Editor:
     ```sql
     SELECT public.process_subscription_expirations();
     ```
- **Expected Behavior:**
  - Return count: `>= 1`.
  - Subscription status changes to `'expired'`.
  - Trainee profile `is_active` set to `false`.
  - Trainee cannot log into the mobile app.
  - System notification dispatched to trainee: *"Your gym subscription has expired."*

---

### [ ] TC-AUT-02: Pre-Deletion Monthly Summary Generation
- **Preconditions:** Trainee John Doe has completed workout sessions logged in current month.
- **Steps:**
  1. Execute in SQL Editor:
     ```sql
     SELECT public.generate_monthly_workout_summaries();
     SELECT public.generate_monthly_nutrition_summaries();
     ```
- **Expected Behavior:**
  - Upserts aggregated records into `public.monthly_workout_summaries` and `public.monthly_nutrition_summaries`.
  - Detailed logs (sessions, sets, reps, meal items) are preserved in summary metrics before cleanup.
- **Verification Query:**
  ```sql
  SELECT trainee_id, month, year, total_sessions, adherence_percentage 
  FROM public.monthly_workout_summaries;
  ```

---

### [ ] TC-AUT-03: 30-Day Detailed Log Cleanup
- **Preconditions:** Insert a sample message dated 35 days ago:
  ```sql
  INSERT INTO public.messages (conversation_id, sender_id, content, created_at)
  VALUES ('c1111111-cccc-cccc-cccc-cccccccccccc', '22222222-2222-2222-2222-222222222222', 'Old message', now() - interval '35 days');
  ```
- **Steps:**
  1. Execute in SQL Editor:
     ```sql
     SELECT * FROM public.cleanup_detailed_logs();
     ```
- **Expected Behavior:**
  - The message older than 30 days is permanently deleted.
  - Workout plans and nutrition plans are NEVER deleted (retention rule verified).

---

### [ ] TC-AUT-04: Master Daily Maintenance Coordination
- **Steps:**
  1. Execute master procedure:
     ```sql
     SELECT public.run_daily_maintenance();
     ```
- **Expected Result:**
  - Returns JSON object with status `'success'`, execution timestamp, and tally of all executed maintenance operations.

---

## 3. Test Execution Sign-Off Sheet

| Test Suite | Total Scenarios | Pass | Fail | Blocked | Tester Name | Date Executed |
| :--- | :---: | :---: | :---: | :---: | :--- | :--- |
| **Suite 1: Auth & Access** | 6 | [ ] | [ ] | [ ] | ____________ | ____-__-__ |
| **Suite 2: Owner Workflows** | 6 | [ ] | [ ] | [ ] | ____________ | ____-__-__ |
| **Suite 3: Trainer Workflows** | 7 | [ ] | [ ] | [ ] | ____________ | ____-__-__ |
| **Suite 4: Security Isolation** | 3 | [ ] | [ ] | [ ] | ____________ | ____-__-__ |
| **Suite 5: Realtime Messages** | 2 | [ ] | [ ] | [ ] | ____________ | ____-__-__ |
| **Suite 6: UI & Localization** | 2 | [ ] | [ ] | [ ] | ____________ | ____-__-__ |
| **Suite 7: Automation** | 4 | [ ] | [ ] | [ ] | ____________ | ____-__-__ |
| **TOTAL** | **30** | | | | | |

