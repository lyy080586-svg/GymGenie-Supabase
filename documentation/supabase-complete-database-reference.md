# GymGenie — Complete Supabase Database Blueprint & Schema Reference

**Document Version:** 1.0.0  
**Target Engine:** PostgreSQL 15+ (Supabase)  
**Security Architecture:** Multi-Role Row Level Security (RLS) with Helper Functions  
**Application Scope:** GymGenie Web (Owner & Trainer) and Mobile (Owner, Trainer & Trainee)

---

## Executive Architectural Summary

The GymGenie database is engineered as a production-grade relational schema on top of Supabase PostgreSQL. It enforces gym data boundaries, personal privacy protections, automated data retention, and bilingual support (Arabic and English).

The database contains **27 application tables** partitioned across **7 functional domains**:
1. **Users & Access Management (5 tables):** `profiles`, `trainer_profiles`, `trainee_profiles`, `trainer_assignments`, `user_preferences`
2. **Subscription Management (2 tables):** `subscriptions`, `subscription_history`
3. **Workout Management (7 tables):** `exercises`, `workout_plans`, `workout_days`, `workout_plan_exercises`, `workout_sessions`, `workout_exercise_logs`, `workout_set_logs`
4. **Nutrition Management (5 tables):** `foods`, `diet_plans`, `diet_plan_meals`, `diet_meal_items`, `meal_logs`
5. **Reports & Statistics (2 tables):** `monthly_workout_summaries`, `monthly_nutrition_summaries`
6. **Chat & Notifications (5 tables):** `conversations`, `conversation_members`, `messages`, `notifications`, `device_tokens`
7. **Progress Tracking (1 table):** `progress_photos`

---

## 1. System Enums & PostgreSQL Extensions

### 1.1 Extensions
- **`uuid-ossp`:** Provides `uuid_generate_v4()` for primary key generation.
- **`pgcrypto`:** Provides cryptographic hashing (`crypt`, `gen_salt`) used during seed provisioning and verification.
- **`pg_cron`:** Native scheduled job orchestrator for daily maintenance routines.

### 1.2 Enumerated Types (Enums)
```sql
CREATE TYPE user_role AS ENUM ('owner', 'trainer', 'trainee');
CREATE TYPE subscription_status AS ENUM ('active', 'paused', 'expired', 'cancelled');
CREATE TYPE exercise_status AS ENUM ('completed', 'skipped', 'incomplete');
CREATE TYPE conversation_type AS ENUM ('direct', 'group');
CREATE TYPE photo_type AS ENUM ('before', 'after');
CREATE TYPE notification_type AS ENUM (
  'message',
  'nutrition_plan',
  'workout_reminder',
  'subscription_expiring',
  'subscription_expired',
  'renewal_reminder',
  'workout_plan',
  'workout_plan_updated'
);
```

---

## 2. Complete Database Tables Inventory

---

### Module A: Users and Access Management

#### Table A.1: `public.profiles`
- **Purpose:** Primary user profile table extending Supabase `auth.users`. Holds shared identity, contact info, active status, and primary role.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | None | PK, FK | References `auth.users(id)` ON DELETE CASCADE |
| `email` | `TEXT` | NO | None | — | Valid email format |
| `full_name` | `TEXT` | NO | None | — | Display name |
| `phone` | `TEXT` | YES | NULL | — | Contact telephone |
| `role` | `user_role` | NO | None | — | Enum: `'owner'`, `'trainer'`, `'trainee'` |
| `avatar_url` | `TEXT` | YES | NULL | — | URL in `avatars` storage bucket |
| `is_active` | `BOOLEAN` | NO | `true` | — | Account activation toggle |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | System creation timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Last modification timestamp |

- **Indexes:**
  - `idx_profiles_role` ON `profiles(role)`
  - `idx_profiles_email` ON `profiles(email)`
  - `idx_profiles_is_active` ON `profiles(is_active)`
- **Relationships:**
  - 1:1 with `auth.users` (Parent)
  - 1:1 with `trainer_profiles` (Child, if role = 'trainer')
  - 1:1 with `trainee_profiles` (Child, if role = 'trainee')
  - 1:1 with `user_preferences` (Child)
  - 1:M with `trainer_assignments`, `subscriptions`, `notifications`, `device_tokens`
- **Application Modules:** AuthStore, AppLayout, Topbar, TrainersPage, TraineesPage, SettingsPage.
- **Permissions:**
  - Gym Owner: Full CRUD (cannot delete self).
  - Trainer: Read all profiles (names/avatars), update own profile (role locked).
  - Trainee: Read profiles, update own profile (role locked).

---

#### Table A.2: `public.trainer_profiles`
- **Purpose:** Supplementary information specific to coaches and trainers.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | None | PK, FK | References `public.profiles(id)` ON DELETE CASCADE |
| `specialization` | `TEXT` | YES | NULL | — | E.g., Powerlifting, Hypertrophy, Crossfit |
| `bio` | `TEXT` | YES | NULL | — | Professional bio / notes |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | System creation timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Last modification timestamp |

- **Indexes:** Primary Key index on `id`.
- **Relationships:** 1:1 with `public.profiles`.
- **Application Modules:** TrainerService, TrainersPage, TrainerDashboard.
- **Permissions:** Owner full CRUD; Trainer can read and update own record.

---

#### Table A.3: `public.trainee_profiles`
- **Purpose:** Biological, physical, and medical restriction metrics for trainees.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | None | PK, FK | References `public.profiles(id)` ON DELETE CASCADE |
| `date_of_birth` | `DATE` | YES | NULL | — | Birth date for age calculation |
| `height_cm` | `DECIMAL(5,2)`| YES | NULL | — | Height in centimeters |
| `weight_kg` | `DECIMAL(5,2)`| YES | NULL | — | Baseline bodyweight in kilograms |
| `fitness_goal` | `TEXT` | YES | NULL | — | Goal (Fat loss, Hypertrophy, Rehab) |
| `medical_notes` | `TEXT` | YES | NULL | — | Injuries, medical conditions, restrictions |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | System creation timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Last modification timestamp |

- **Indexes:** Primary Key index on `id`.
- **Relationships:** 1:1 with `public.profiles`.
- **Application Modules:** TraineeService, TraineesPage, MyTraineesPage (Drawer).
- **Permissions:**
  - Owner: Full CRUD.
  - Assigned Trainer: Read only.
  - Trainee: Read and update own record.

---

#### Table A.4: `public.trainer_assignments`
- **Purpose:** Junction entity assigning a specific trainer to a trainee. Enforces single-active-trainer business logic.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique assignment record ID |
| `trainer_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `trainee_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `assigned_by` | `UUID` | NO | None | FK | References `public.profiles(id)` (Gym Owner) |
| `assigned_at` | `TIMESTAMPTZ` | NO | `now()` | — | Assignment date |
| `is_active` | `BOOLEAN` | NO | `true` | — | Current assignment flag |

- **Indexes:**
  - `idx_trainer_assignments_trainer_id` ON `trainer_assignments(trainer_id)`
  - `idx_trainer_assignments_trainee_id` ON `trainer_assignments(trainee_id)`
  - `idx_trainer_assignments_active` ON `trainer_assignments(is_active)`
  - Partial Unique Index: `UNIQUE(trainee_id) WHERE (is_active = true)` (A trainee can have only 1 active trainer).
- **Relationships:** M:M junction between Trainer and Trainee.
- **Application Modules:** TraineeService, TrainersPage, TraineesPage, `is_trainer_of()` RLS helper function.
- **Permissions:** Owner full CRUD; Trainers and Trainees can view their own active assignment.

---

#### Table A.5: `public.user_preferences`
- **Purpose:** Stores user interface customizations (Theme, Language) across devices.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | None | PK, FK | References `public.profiles(id)` ON DELETE CASCADE |
| `language` | `TEXT` | NO | `'en'` | — | `CHECK (language IN ('en', 'ar'))` |
| `theme` | `TEXT` | NO | `'light'` | — | `CHECK (theme IN ('light', 'dark'))` |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Creation timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Last update timestamp |

- **Indexes:** Primary Key index on `id`.
- **Relationships:** 1:1 with `public.profiles`.
- **Application Modules:** AuthStore, AppStore, SettingsPage, Topbar.
- **Permissions:** Authenticated users manage their own row (`id = auth.uid()`).

---

### Module B: Subscription Management

#### Table B.1: `public.subscriptions`
- **Purpose:** Stores trainee membership contracts, lifecycle status, start/end dates, and renewal markers.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique subscription ID |
| `trainee_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `start_date` | `DATE` | NO | None | — | Membership commencement |
| `end_date` | `DATE` | NO | None | — | Membership expiration date |
| `status` | `subscription_status` | NO | `'active'` | — | Enum: `'active'`, `'paused'`, `'expired'`, `'cancelled'` |
| `created_by` | `UUID` | NO | None | FK | References `public.profiles(id)` (Owner) |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Check Constraint:** `CHECK (end_date >= start_date)`.
- **Indexes:**
  - `idx_subscriptions_trainee_id` ON `subscriptions(trainee_id)`
  - `idx_subscriptions_status` ON `subscriptions(status)`
  - `idx_subscriptions_end_date` ON `subscriptions(end_date)`
- **Relationships:** 1:M with `subscription_history`.
- **Application Modules:** SubscriptionService, SubscriptionsPage, OwnerDashboardPage, TrainerDashboardPage, `process_subscription_expirations()`.
- **Permissions:** Owner full CRUD; Assigned Trainer read only; Trainee read own only.

---

#### Table B.2: `public.subscription_history`
- **Purpose:** Immutable audit log tracking state transitions (created, paused, resumed, renewed, cancelled, expired).
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique history ID |
| `subscription_id` | `UUID` | NO | None | FK | References `public.subscriptions(id)` ON DELETE CASCADE |
| `action` | `TEXT` | NO | None | — | E.g. `'created'`, `'renewed'`, `'paused'`, `'cancelled'`, `'expired'` |
| `previous_status` | `subscription_status` | YES | NULL | — | Pre-action status |
| `new_status` | `subscription_status` | NO | None | — | Post-action status |
| `performed_by` | `UUID` | NO | None | FK | References `public.profiles(id)` |
| `notes` | `TEXT` | YES | NULL | — | Optional notes / audit rationale |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Audit event timestamp |

- **Indexes:** `idx_subscription_history_subscription_id` ON `subscription_history(subscription_id)`.
- **Relationships:** N:1 with `subscriptions`.
- **Application Modules:** SubscriptionService, SubscriptionsPage.
- **Permissions:** Owner read/write; Assigned Trainer and Trainee read only.

---

### Module C: Workout Management

#### Table C.1: `public.exercises`
- **Purpose:** Central gym catalog of exercises, video demonstrations, and technique instructions.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique exercise ID |
| `name` | `TEXT` | NO | None | — | Exercise name |
| `description` | `TEXT` | YES | NULL | — | Instructions & target muscles |
| `video_url` | `TEXT` | YES | NULL | — | YouTube or Google Drive video demonstration URL |
| `image_url` | `TEXT` | YES | NULL | — | Google Drive or Unsplash preview URL |
| `created_by` | `UUID` | NO | None | FK | References `public.profiles(id)` |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:** `idx_exercises_name` ON `exercises(name)`.
- **Relationships:** 1:M with `workout_plan_exercises`, `workout_exercise_logs`.
- **Application Modules:** ExerciseService, ExerciseLibraryPage, WorkoutPlansPage.
- **Permissions:** Owner full CRUD; Trainer and Trainee read only.

---

#### Table C.2: `public.workout_plans`
- **Purpose:** Individualized training program assigned to a specific trainee.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique plan ID |
| `trainee_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `trainer_id` | `UUID` | NO | None | FK | References `public.profiles(id)` |
| `name` | `TEXT` | NO | None | — | Plan title |
| `duration_type` | `TEXT` | NO | None | — | `CHECK (duration_type IN ('weekly', 'monthly'))` |
| `is_active` | `BOOLEAN` | NO | `true` | — | Active status |
| `start_date` | `DATE` | YES | NULL | — | Optional schedule start |
| `end_date` | `DATE` | YES | NULL | — | Optional schedule end |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:**
  - `idx_workout_plans_trainee_id` ON `workout_plans(trainee_id)`
  - `idx_workout_plans_trainer_id` ON `workout_plans(trainer_id)`
  - `idx_workout_plans_active` ON `workout_plans(is_active)`
- **Relationships:** 1:M with `workout_days`, `workout_sessions`.
- **Application Modules:** WorkoutService, WorkoutPlansPage, MyTraineesPage.
- **Permissions:** Assigned Trainer full CRUD; Owner read all; Trainee read own active plans.

---

#### Table C.3: `public.workout_days`
- **Purpose:** Specific training days (e.g., Day 1: Upper Body) within a workout plan.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique day ID |
| `workout_plan_id` | `UUID` | NO | None | FK | References `public.workout_plans(id)` ON DELETE CASCADE |
| `day_number` | `INTEGER` | NO | None | — | `CHECK (day_number BETWEEN 1 AND 7)` |
| `name` | `TEXT` | NO | None | — | Day title (e.g. "Chest & Triceps") |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:** `idx_workout_days_plan_id` ON `workout_days(workout_plan_id)`.
- **Relationships:** 1:M with `workout_plan_exercises`.

---

#### Table C.4: `public.workout_plan_exercises`
- **Purpose:** Junction entity defining exercises, target sets, reps, and rest timers for a specific workout day.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique item ID |
| `workout_day_id` | `UUID` | NO | None | FK | References `public.workout_days(id)` ON DELETE CASCADE |
| `exercise_id` | `UUID` | NO | None | FK | References `public.exercises(id)` ON DELETE RESTRICT |
| `order_in_day` | `INTEGER` | NO | `1` | — | Display order |
| `target_sets` | `INTEGER` | NO | None | — | `CHECK (target_sets > 0)` |
| `target_repetitions` | `INTEGER` | NO | None | — | `CHECK (target_repetitions > 0)` |
| `target_rest_seconds`| `INTEGER` | NO | `120` | — | Rest timer between sets (SRS: 120s) |
| `notes` | `TEXT` | YES | NULL | — | Coaching instructions |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:** `idx_workout_plan_exercises_day_id` ON `workout_plan_exercises(workout_day_id)`.

---

#### Table C.5: `public.workout_sessions`
- **Purpose:** Tracks actual execution of a workout by a trainee.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique session ID |
| `trainee_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `workout_plan_id` | `UUID` | YES | NULL | FK | References `public.workout_plans(id)` ON DELETE SET NULL |
| `workout_day_id` | `UUID` | YES | NULL | FK | References `public.workout_days(id)` ON DELETE SET NULL |
| `started_at` | `TIMESTAMPTZ` | NO | `now()` | — | Session start |
| `ended_at` | `TIMESTAMPTZ` | YES | NULL | — | Session end |
| `status` | `TEXT` | NO | `'in_progress'`| — | `CHECK (status IN ('in_progress', 'completed', 'abandoned'))` |
| `notes` | `TEXT` | YES | NULL | — | Trainee session notes |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Auto-deletion target (30-day retention) |

- **Indexes:**
  - `idx_workout_sessions_trainee_id` ON `workout_sessions(trainee_id)`
  - `idx_workout_sessions_created_at` ON `workout_sessions(created_at)`
- **Retention:** Permanently pruned after 30 rolling days by `cleanup_detailed_logs()`.

---

#### Table C.6: `public.workout_exercise_logs`
- **Purpose:** Logs status (completed, skipped, incomplete) and rationale for each exercise executed in a session.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique log ID |
| `session_id` | `UUID` | NO | None | FK | References `public.workout_sessions(id)` ON DELETE CASCADE |
| `exercise_id` | `UUID` | NO | None | FK | References `public.exercises(id)` |
| `status` | `exercise_status` | NO | `'completed'`| — | Enum: `'completed'`, `'skipped'`, `'incomplete'` |
| `reason_incomplete` | `TEXT` | YES | NULL | — | Mandatory if status = `'incomplete'` (SRS 5.4) |
| `order_in_session` | `INTEGER` | NO | `1` | — | Order of execution |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:** `idx_workout_exercise_logs_session_id` ON `workout_exercise_logs(session_id)`.

---

#### Table C.7: `public.workout_set_logs`
- **Purpose:** Granular performance log per set (actual repetitions, weight used, rest taken).
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique set log ID |
| `exercise_log_id` | `UUID` | NO | None | FK | References `public.workout_exercise_logs(id)` ON DELETE CASCADE |
| `set_number` | `INTEGER` | NO | None | — | 1, 2, 3, etc. |
| `target_repetitions` | `INTEGER` | YES | NULL | — | Prescribed repetitions |
| `actual_repetitions` | `INTEGER` | YES | NULL | — | Actual repetitions performed |
| `weight_kg` | `DECIMAL(6,2)`| YES | NULL | — | Weight in kg used |
| `is_completed` | `BOOLEAN` | NO | `true` | — | Success flag |
| `rest_seconds_taken` | `INTEGER` | YES | NULL | — | Actual rest recorded |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:** `idx_workout_set_logs_exercise_log_id` ON `workout_set_logs(exercise_log_id)`.

---

### Module D: Nutrition Management

#### Table D.1: `public.foods`
- **Purpose:** Central food library storing calorie, protein, and carbohydrate values strictly calibrated per 100 grams.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique food ID |
| `name` | `TEXT` | NO | None | — | Food title |
| `description` | `TEXT` | YES | NULL | — | Dietary details |
| `image_url` | `TEXT` | YES | NULL | — | Google Drive or CDN preview |
| `calories_per_100g` | `DECIMAL(8,2)`| NO | `0` | — | Energy (kcal / 100g) |
| `protein_per_100g` | `DECIMAL(8,2)`| NO | `0` | — | Protein (g / 100g) |
| `carbs_per_100g` | `DECIMAL(8,2)`| NO | `0` | — | Carbohydrates (g / 100g) |
| `created_by` | `UUID` | NO | None | FK | References `public.profiles(id)` |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:** `idx_foods_name` ON `foods(name)`.
- **Application Modules:** FoodService, FoodLibraryPage, NutritionPlansPage.
- **Permissions:** Owner full CRUD; Trainer and Trainee read only.

---

#### Table D.2: `public.diet_plans`
- **Purpose:** Prescribed nutritional diet protocol assigned to a trainee with daily targets.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique plan ID |
| `trainee_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `trainer_id` | `UUID` | NO | None | FK | References `public.profiles(id)` |
| `name` | `TEXT` | NO | None | — | Plan title |
| `is_active` | `BOOLEAN` | NO | `true` | — | Active status |
| `daily_calorie_target` | `INTEGER` | NO | None | — | `CHECK (daily_calorie_target > 0)` |
| `daily_protein_target` | `INTEGER` | NO | None | — | `CHECK (daily_protein_target >= 0)` |
| `daily_carbs_target` | `INTEGER` | NO | None | — | `CHECK (daily_carbs_target >= 0)` |
| `notes` | `TEXT` | YES | NULL | — | Dietary instructions |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:**
  - `idx_diet_plans_trainee_id` ON `diet_plans(trainee_id)`
  - `idx_diet_plans_trainer_id` ON `diet_plans(trainer_id)`
  - `idx_diet_plans_active` ON `diet_plans(is_active)`
- **Relationships:** 1:M with `diet_plan_meals`.
- **Application Modules:** NutritionService, NutritionPlansPage, MyTraineesPage.
- **Permissions:** Assigned Trainer full CRUD; Owner read all; Trainee read own active plan.

---

#### Table D.3: `public.diet_plan_meals`
- **Purpose:** Scheduled daily meals (e.g. Breakfast, Pre-Workout, Lunch) within a diet plan.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique meal ID |
| `diet_plan_id` | `UUID` | NO | None | FK | References `public.diet_plans(id)` ON DELETE CASCADE |
| `meal_number` | `INTEGER` | NO | None | — | 1, 2, 3, etc. |
| `name` | `TEXT` | NO | None | — | Meal name (e.g. "Breakfast") |
| `target_time` | `TIME` | YES | NULL | — | Recommended consumption time |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:** `idx_diet_plan_meals_diet_plan_id` ON `diet_plan_meals(diet_plan_id)`.
- **Relationships:** 1:M with `diet_meal_items`.

---

#### Table D.4: `public.diet_meal_items`
- **Purpose:** Food items and gram quantities assigned to each scheduled meal.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique item ID |
| `diet_plan_meal_id` | `UUID` | NO | None | FK | References `public.diet_plan_meals(id)` ON DELETE CASCADE |
| `food_id` | `UUID` | NO | None | FK | References `public.foods(id)` ON DELETE RESTRICT |
| `quantity_grams` | `DECIMAL(8,2)`| NO | None | — | `CHECK (quantity_grams > 0)` |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:**
  - `idx_diet_meal_items_meal_id` ON `diet_meal_items(diet_plan_meal_id)`
  - `idx_diet_meal_items_food_id` ON `diet_meal_items(food_id)`

---

#### Table D.5: `public.meal_logs`
- **Purpose:** Daily food consumption diary entered by the trainee.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique log ID |
| `trainee_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `food_id` | `UUID` | NO | None | FK | References `public.foods(id)` |
| `quantity_grams` | `DECIMAL(8,2)`| NO | None | — | Consumed weight in grams |
| `calories` | `DECIMAL(8,2)`| NO | None | — | Computed calories |
| `protein` | `DECIMAL(8,2)`| NO | None | — | Computed protein (g) |
| `carbs` | `DECIMAL(8,2)`| NO | None | — | Computed carbohydrates (g) |
| `meal_name` | `TEXT` | YES | NULL | — | Meal label |
| `logged_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp of consumption |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Auto-deletion target (30-day retention) |

- **Indexes:**
  - `idx_meal_logs_trainee_id` ON `meal_logs(trainee_id)`
  - `idx_meal_logs_logged_at` ON `meal_logs(trainee_id, logged_at)`
- **CRITICAL PRIVACY RULE (SRS Section 9.2):** **The Gym Owner has ZERO SELECT or modification permissions on this table.**
- **Retention:** Aggregated into `monthly_nutrition_summaries` before 30-day automated deletion.

---

### Module E: Reports and Statistics

#### Table E.1: `public.monthly_workout_summaries`
- **Purpose:** Aggregated monthly training statistics. Persisted until calendar year end.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique summary ID |
| `trainee_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `month` | `INTEGER` | NO | None | — | `CHECK (month BETWEEN 1 AND 12)` |
| `year` | `INTEGER` | NO | None | — | `CHECK (year >= 2024)` |
| `total_sessions` | `INTEGER` | NO | `0` | — | Sessions performed in month |
| `completed_exercises`| `INTEGER` | NO | `0` | — | Completed exercises count |
| `skipped_exercises` | `INTEGER` | NO | `0` | — | Skipped exercises count |
| `incomplete_exercises`| `INTEGER`| NO | `0` | — | Incomplete exercises count |
| `total_sets` | `INTEGER` | NO | `0` | — | Total completed sets |
| `total_repetitions` | `INTEGER` | NO | `0` | — | Total repetitions performed |
| `adherence_percentage`| `DECIMAL(5,2)`| NO | `0` | — | Percentage of completed exercises |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Unique Constraint:** `UNIQUE(trainee_id, month, year)`.
- **Indexes:** `idx_monthly_workout_summaries_trainee_id` ON `monthly_workout_summaries(trainee_id)`.
- **Permissions:** Owner read all; Assigned Trainer read assigned trainees; Trainee read own.

---

#### Table E.2: `public.monthly_nutrition_summaries`
- **Purpose:** Aggregated monthly dietary statistics. Persisted until calendar year end.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique summary ID |
| `trainee_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `month` | `INTEGER` | NO | None | — | `CHECK (month BETWEEN 1 AND 12)` |
| `year` | `INTEGER` | NO | None | — | `CHECK (year >= 2024)` |
| `avg_daily_calories` | `DECIMAL(8,2)`| NO | `0` | — | Average daily calories |
| `avg_daily_protein` | `DECIMAL(8,2)`| NO | `0` | — | Average daily protein (g) |
| `avg_daily_carbs` | `DECIMAL(8,2)`| NO | `0` | — | Average daily carbohydrates (g) |
| `days_with_meals` | `INTEGER` | NO | `0` | — | Days food was logged |
| `adherence_percentage`| `DECIMAL(5,2)`| NO | `0` | — | Days logged / days in month |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Unique Constraint:** `UNIQUE(trainee_id, month, year)`.
- **Indexes:** `idx_monthly_nutrition_summaries_trainee_id` ON `monthly_nutrition_summaries(trainee_id)`.
- **Permissions:** Owner read all; Assigned Trainer read assigned trainees; Trainee read own.

---

### Module F: Chat and Notifications

#### Table F.1: `public.conversations`
- **Purpose:** Header entity for 1-on-1 direct conversations and multi-trainer group chats.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique conversation ID |
| `type` | `conversation_type` | NO | `'direct'` | — | Enum: `'direct'`, `'group'` |
| `name` | `TEXT` | YES | NULL | — | Group name (mandatory for group chats) |
| `created_by` | `UUID` | NO | None | FK | References `public.profiles(id)` |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Realtime:** Enabled in `supabase_realtime`.

---

#### Table F.2: `public.conversation_members`
- **Purpose:** Membership roster for conversations. Controls chat access and unread badge tracking.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique member ID |
| `conversation_id` | `UUID` | NO | None | FK | References `public.conversations(id)` ON DELETE CASCADE |
| `user_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `joined_at` | `TIMESTAMPTZ` | NO | `now()` | — | Membership join time |
| `last_read_at` | `TIMESTAMPTZ` | YES | NULL | — | Last message read timestamp |

- **Unique Constraint:** `UNIQUE(conversation_id, user_id)`.
- **Indexes:**
  - `idx_conversation_members_conversation_id` ON `conversation_members(conversation_id)`
  - `idx_conversation_members_user_id` ON `conversation_members(user_id)`

---

#### Table F.3: `public.messages`
- **Purpose:** Text-only messages. Subject to strict 30-day automated deletion.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique message ID |
| `conversation_id` | `UUID` | NO | None | FK | References `public.conversations(id)` ON DELETE CASCADE |
| `sender_id` | `UUID` | NO | None | FK | References `public.profiles(id)` |
| `content` | `TEXT` | NO | None | — | Text only. `CHECK (char_length(content) > 0)` |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Auto-deletion target (30-day retention) |

- **Indexes:**
  - `idx_messages_conversation_id` ON `messages(conversation_id)`
  - `idx_messages_created_at` ON `messages(conversation_id, created_at)`
- **Realtime:** Enabled in `supabase_realtime`.
- **Retention:** Pruned automatically after 30 rolling days by `cleanup_detailed_logs()`.

---

#### Table F.4: `public.notifications`
- **Purpose:** In-app alert notifications with deep link metadata.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique notification ID |
| `user_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `type` | `notification_type` | NO | None | — | Enum of notification categories |
| `title` | `TEXT` | NO | None | — | Notification title |
| `body` | `TEXT` | NO | None | — | Notification body message |
| `data` | `JSONB` | NO | `'{}'` | — | Deep link payload (e.g. plan_id, conversation_id) |
| `is_read` | `BOOLEAN` | NO | `false` | — | Read status |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Indexes:**
  - `idx_notifications_user_id` ON `notifications(user_id)`
  - `idx_notifications_unread` ON `notifications(user_id, is_read)`
- **Realtime:** Enabled in `supabase_realtime`.

---

#### Table F.5: `public.device_tokens`
- **Purpose:** Push notification device registration tokens (FCM) for mobile devices.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique record ID |
| `user_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `token` | `TEXT` | NO | None | — | FCM device registration token |
| `platform` | `TEXT` | NO | None | — | `CHECK (platform IN ('android', 'ios', 'web'))` |
| `created_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |
| `updated_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Unique Constraint:** `UNIQUE(token)`.
- **Indexes:** `idx_device_tokens_user_id` ON `device_tokens(user_id)`.

---

### Module G: Progress Tracking

#### Table G.1: `public.progress_photos`
- **Purpose:** Monthly Before and After physique photographs for physical progress evaluation.
- **Columns:**

| Column | Data Type | Nullable | Default | PK/FK | Constraints / Rules |
| :--- | :--- | :---: | :--- | :---: | :--- |
| `id` | `UUID` | NO | `uuid_generate_v4()` | PK | Unique record ID |
| `trainee_id` | `UUID` | NO | None | FK | References `public.profiles(id)` ON DELETE CASCADE |
| `photo_type` | `photo_type` | NO | None | — | Enum: `'before'`, `'after'` |
| `storage_path` | `TEXT` | NO | None | — | Path in `progress-photos` private bucket |
| `month` | `INTEGER` | NO | None | — | `CHECK (month BETWEEN 1 AND 12)` |
| `year` | `INTEGER` | NO | None | — | Calendar year |
| `uploaded_at` | `TIMESTAMPTZ` | NO | `now()` | — | Timestamp |

- **Unique Constraint:** `UNIQUE(trainee_id, photo_type, month, year)`.
- **Indexes:** `idx_progress_photos_trainee_id` ON `progress_photos(trainee_id)`.
- **CRITICAL PRIVACY RULE (SRS Section 9.2 & Section 13.2):**
  - **The Gym Owner has ZERO read/write access. Default deny.**
  - **Only the currently assigned trainer can read a trainee's progress photos.**
- **Retention:** Rotated automatically when a new month begins by `cleanup_progress_photos()`.

---

## 3. Entity Relationship Diagram (ERD)

```mermaid
erDiagram
  auth_users ||--|| profiles : "1:1 identity"
  profiles ||--o| trainer_profiles : "1:1 extension"
  profiles ||--o| trainee_profiles : "1:1 extension"
  profiles ||--|| user_preferences : "1:1 settings"

  profiles ||--o{ trainer_assignments : "assigns / belongs to"
  profiles ||--o{ subscriptions : "holds membership"
  subscriptions ||--o{ subscription_history : "audit transitions"

  profiles ||--o{ exercises : "creates"
  profiles ||--o{ workout_plans : "coaches / trains"
  workout_plans ||--|{ workout_days : "contains"
  workout_days ||--|{ workout_plan_exercises : "prescribes"
  exercises ||--o{ workout_plan_exercises : "catalog item"

  profiles ||--o{ workout_sessions : "executes"
  workout_sessions ||--|{ workout_exercise_logs : "records exercise"
  workout_exercise_logs ||--|{ workout_set_logs : "records set"
  exercises ||--o{ workout_exercise_logs : "references"

  profiles ||--o{ foods : "creates"
  profiles ||--o{ diet_plans : "coaches / consumes"
  diet_plans ||--|{ diet_plan_meals : "schedules"
  diet_plan_meals ||--|{ diet_meal_items : "specifies"
  foods ||--o{ diet_meal_items : "catalog item"
  profiles ||--o{ meal_logs : "logs consumption"
  foods ||--o{ meal_logs : "eats"

  profiles ||--o{ monthly_workout_summaries : "aggregates"
  profiles ||--o{ monthly_nutrition_summaries : "aggregates"
  profiles ||--o{ progress_photos : "photographs"

  profiles ||--o{ conversations : "initiates"
  conversations ||--|{ conversation_members : "includes"
  profiles ||--o{ conversation_members : "participates"
  conversations ||--o{ messages : "contains"
  profiles ||--o{ messages : "sends"
  profiles ||--o{ notifications : "receives"
  profiles ||--o{ device_tokens : "registers device"
```

---

## 4. Discrepancy & Enhancement Analysis (SRS vs Implementation)

During the architectural audit, all requirements in the SRS were cross-referenced with the database implementation. The following items represent deliberate design enhancements:

1. **`user_preferences` Table:**  
   *SRS Status:* Required by SRS Section 17.3 ("User preferences must persist across sessions").  
   *Implementation:* Implemented as a dedicated table (`public.user_preferences`) with `language` and `theme` columns, linked 1:1 with `profiles`.
2. **`device_tokens` Table:**  
   *SRS Status:* Recommended in Section 11.5 and Section 12.F for Push Notifications via FCM.  
   *Implementation:* Fully implemented with unique token constraints and platform validation (`'android'`, `'ios'`, `'web'`).
3. **Nutritional Storage Unit (SRS Section 16.4 Decision):**  
   *SRS Status:* SRS noted pending decision on whether to store per 100g or per serving.  
   *Implementation:* Confirmed and standardized as **per 100 grams** (`calories_per_100g`, `protein_per_100g`, `carbs_per_100g`). Food quantities in meals are stored in grams, providing dynamic, scalable macronutrient calculations without rounding error.
4. **Calendar Year Definition (SRS Section 16.3 Decision):**  
   *SRS Status:* SRS noted pending decision on end-of-year definition.  
   *Implementation:* Confirmed as **December 31 / January 1 of each calendar year** (`year < EXTRACT(YEAR FROM CURRENT_DATE)`).

