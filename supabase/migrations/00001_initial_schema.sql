-- =============================================================================
-- GymGenie — Initial Database Schema Migration
-- =============================================================================
-- This migration creates the complete database schema for the GymGenie gym
-- management system. It is designed to run against a fresh Supabase project.
--
-- Sections:
--   A. Extensions & Enum Types
--   B. Helper Functions (RLS utilities)
--   C. Tables
--   D. Indexes
--   E. Trigger Functions & Triggers
--   F. Row Level Security Policies
-- =============================================================================

-- =============================================================================
-- A. EXTENSIONS & ENUM TYPES
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- Enum: user roles
DO $$ BEGIN
  CREATE TYPE user_role AS ENUM ('owner', 'trainer', 'trainee');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- Enum: subscription lifecycle states
DO $$ BEGIN
  CREATE TYPE subscription_status AS ENUM ('active', 'paused', 'expired', 'cancelled');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- Enum: exercise completion states within a workout session
DO $$ BEGIN
  CREATE TYPE exercise_status AS ENUM ('completed', 'skipped', 'incomplete');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- Enum: conversation types
DO $$ BEGIN
  CREATE TYPE conversation_type AS ENUM ('direct', 'group');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- Enum: notification categories
DO $$ BEGIN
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
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- Enum: progress photo classification
DO $$ BEGIN
  CREATE TYPE photo_type AS ENUM ('before', 'after');
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;


-- =============================================================================
-- B. HELPER FUNCTIONS (used by RLS policies — created before tables)
-- =============================================================================

-- Return the role for a given user id.
CREATE OR REPLACE FUNCTION public.get_user_role(user_id UUID)
RETURNS user_role AS $$
  SELECT role FROM public.profiles WHERE id = user_id;
$$ LANGUAGE sql SECURITY DEFINER STABLE;

-- Check whether a user is an owner.
CREATE OR REPLACE FUNCTION public.is_owner(user_id UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS(SELECT 1 FROM public.profiles WHERE id = user_id AND role = 'owner');
$$ LANGUAGE sql SECURITY DEFINER STABLE;

-- Check whether `trainer_id` is the active trainer assigned to `trainee_id`.
CREATE OR REPLACE FUNCTION public.is_trainer_of(p_trainer_id UUID, p_trainee_id UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS(
    SELECT 1
    FROM public.trainer_assignments
    WHERE trainer_assignments.trainer_id  = p_trainer_id
      AND trainer_assignments.trainee_id  = p_trainee_id
      AND trainer_assignments.is_active   = true
  );
$$ LANGUAGE sql SECURITY DEFINER STABLE;


-- =============================================================================
-- C. TABLES
-- =============================================================================

-- ---------------------------------------------------------------------------
-- C.1  Users & Access Management
-- ---------------------------------------------------------------------------

-- Core profile linked 1-to-1 with Supabase auth.users.
CREATE TABLE IF NOT EXISTS public.profiles (
  id          UUID        PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  email       TEXT        NOT NULL,
  full_name   TEXT        NOT NULL,
  phone       TEXT,
  role        user_role   NOT NULL,
  avatar_url  TEXT,
  is_active   BOOLEAN     NOT NULL DEFAULT true,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Additional fields for trainers.
CREATE TABLE IF NOT EXISTS public.trainer_profiles (
  id              UUID        PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  specialization  TEXT,
  bio             TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Additional fields for trainees.
CREATE TABLE IF NOT EXISTS public.trainee_profiles (
  id              UUID          PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  date_of_birth   DATE,
  height          DECIMAL(5,2),
  weight          DECIMAL(5,2),
  goal            TEXT,
  medical_notes   TEXT,
  created_at      TIMESTAMPTZ   NOT NULL DEFAULT now()
);

-- Maps each trainee to exactly one active trainer.
CREATE TABLE IF NOT EXISTS public.trainer_assignments (
  id          UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  trainer_id  UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  trainee_id  UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  assigned_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  assigned_by UUID        REFERENCES public.profiles(id),
  is_active   BOOLEAN     NOT NULL DEFAULT true,
  UNIQUE(trainee_id) -- each trainee has exactly one active trainer
);

-- ---------------------------------------------------------------------------
-- C.2  Subscriptions
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.subscriptions (
  id            UUID                PRIMARY KEY DEFAULT uuid_generate_v4(),
  trainee_id    UUID                NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  start_date    DATE                NOT NULL,
  end_date      DATE                NOT NULL,
  renewal_date  DATE,
  status        subscription_status NOT NULL DEFAULT 'active',
  created_by    UUID                NOT NULL REFERENCES public.profiles(id),
  created_at    TIMESTAMPTZ         NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ         NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.subscription_history (
  id                UUID                PRIMARY KEY DEFAULT uuid_generate_v4(),
  subscription_id   UUID                NOT NULL REFERENCES public.subscriptions(id) ON DELETE CASCADE,
  action            TEXT                NOT NULL, -- 'created', 'renewed', 'paused', 'cancelled', 'expired', 'activated'
  previous_status   subscription_status,
  new_status        subscription_status NOT NULL,
  previous_end_date DATE,
  new_end_date      DATE,
  performed_by      UUID                NOT NULL REFERENCES public.profiles(id),
  notes             TEXT,
  created_at        TIMESTAMPTZ         NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- C.3  Workout Management
-- ---------------------------------------------------------------------------

-- Library of exercises (global, created by owner / trainers).
CREATE TABLE IF NOT EXISTS public.exercises (
  id          UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  name        TEXT        NOT NULL,
  description TEXT,
  video_url   TEXT,
  image_url   TEXT,
  created_by  UUID        NOT NULL REFERENCES public.profiles(id),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- A workout plan belongs to one trainee, created by their trainer.
CREATE TABLE IF NOT EXISTS public.workout_plans (
  id            UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  trainee_id    UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  trainer_id    UUID        NOT NULL REFERENCES public.profiles(id),
  name          TEXT        NOT NULL,
  duration_type TEXT        NOT NULL CHECK (duration_type IN ('weekly', 'monthly')),
  is_active     BOOLEAN     NOT NULL DEFAULT true,
  start_date    DATE,
  end_date      DATE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Days within a workout plan.
CREATE TABLE IF NOT EXISTS public.workout_days (
  id               UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  workout_plan_id  UUID        NOT NULL REFERENCES public.workout_plans(id) ON DELETE CASCADE,
  day_of_week      INTEGER     NOT NULL CHECK (day_of_week BETWEEN 0 AND 6), -- 0=Sun, 6=Sat
  name             TEXT,
  sort_order       INTEGER     NOT NULL DEFAULT 0,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Exercises prescribed for a specific workout day.
CREATE TABLE IF NOT EXISTS public.workout_plan_exercises (
  id              UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  workout_day_id  UUID        NOT NULL REFERENCES public.workout_days(id) ON DELETE CASCADE,
  exercise_id     UUID        NOT NULL REFERENCES public.exercises(id),
  sets            INTEGER     NOT NULL DEFAULT 3,
  repetitions     INTEGER     NOT NULL DEFAULT 10,
  sort_order      INTEGER     NOT NULL DEFAULT 0,
  notes           TEXT,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- A trainee's actual workout session.
CREATE TABLE IF NOT EXISTS public.workout_sessions (
  id               UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  trainee_id       UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  workout_plan_id  UUID        NOT NULL REFERENCES public.workout_plans(id),
  workout_day_id   UUID        REFERENCES public.workout_days(id),
  started_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at     TIMESTAMPTZ,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Per-exercise log within a session.
CREATE TABLE IF NOT EXISTS public.workout_exercise_logs (
  id                      UUID            PRIMARY KEY DEFAULT uuid_generate_v4(),
  session_id              UUID            NOT NULL REFERENCES public.workout_sessions(id) ON DELETE CASCADE,
  exercise_id             UUID            NOT NULL REFERENCES public.exercises(id),
  workout_plan_exercise_id UUID           REFERENCES public.workout_plan_exercises(id),
  status                  exercise_status NOT NULL DEFAULT 'completed',
  skip_reason             TEXT,
  incomplete_reason       TEXT,
  sort_order              INTEGER         NOT NULL DEFAULT 0,
  created_at              TIMESTAMPTZ     NOT NULL DEFAULT now()
);

-- Individual set data within an exercise log.
CREATE TABLE IF NOT EXISTS public.workout_set_logs (
  id                  UUID          PRIMARY KEY DEFAULT uuid_generate_v4(),
  exercise_log_id     UUID          NOT NULL REFERENCES public.workout_exercise_logs(id) ON DELETE CASCADE,
  set_number          INTEGER       NOT NULL,
  target_repetitions  INTEGER       NOT NULL,
  actual_repetitions  INTEGER,
  weight_kg           DECIMAL(6,2),
  is_completed        BOOLEAN       NOT NULL DEFAULT false,
  created_at          TIMESTAMPTZ   NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- C.4  Nutrition Management
-- ---------------------------------------------------------------------------

-- Library of food items.
CREATE TABLE IF NOT EXISTS public.foods (
  id                  UUID          PRIMARY KEY DEFAULT uuid_generate_v4(),
  name                TEXT          NOT NULL,
  description         TEXT,
  image_url           TEXT,
  calories_per_100g   DECIMAL(8,2)  NOT NULL DEFAULT 0,
  protein_per_100g    DECIMAL(8,2)  NOT NULL DEFAULT 0,
  carbs_per_100g      DECIMAL(8,2)  NOT NULL DEFAULT 0,
  created_by          UUID          NOT NULL REFERENCES public.profiles(id),
  created_at          TIMESTAMPTZ   NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ   NOT NULL DEFAULT now()
);

-- A diet plan for one trainee.
CREATE TABLE IF NOT EXISTS public.diet_plans (
  id                    UUID          PRIMARY KEY DEFAULT uuid_generate_v4(),
  trainee_id            UUID          NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  trainer_id            UUID          NOT NULL REFERENCES public.profiles(id),
  name                  TEXT          NOT NULL,
  daily_calorie_target  DECIMAL(8,2),
  daily_protein_target  DECIMAL(8,2),
  daily_carbs_target    DECIMAL(8,2),
  is_active             BOOLEAN       NOT NULL DEFAULT true,
  start_date            DATE,
  end_date              DATE,
  created_at            TIMESTAMPTZ   NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ   NOT NULL DEFAULT now()
);

-- Meals within a diet plan.
CREATE TABLE IF NOT EXISTS public.diet_plan_meals (
  id            UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  diet_plan_id  UUID        NOT NULL REFERENCES public.diet_plans(id) ON DELETE CASCADE,
  name          TEXT        NOT NULL,
  sort_order    INTEGER     NOT NULL DEFAULT 0,
  day_of_week   INTEGER     CHECK (day_of_week BETWEEN 0 AND 6),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Food items within a meal.
CREATE TABLE IF NOT EXISTS public.diet_meal_items (
  id              UUID          PRIMARY KEY DEFAULT uuid_generate_v4(),
  meal_id         UUID          NOT NULL REFERENCES public.diet_plan_meals(id) ON DELETE CASCADE,
  food_id         UUID          NOT NULL REFERENCES public.foods(id),
  quantity_grams  DECIMAL(8,2)  NOT NULL,
  sort_order      INTEGER       NOT NULL DEFAULT 0,
  created_at      TIMESTAMPTZ   NOT NULL DEFAULT now()
);

-- Trainee's daily food intake log.
CREATE TABLE IF NOT EXISTS public.meal_logs (
  id              UUID          PRIMARY KEY DEFAULT uuid_generate_v4(),
  trainee_id      UUID          NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  food_id         UUID          NOT NULL REFERENCES public.foods(id),
  quantity_grams  DECIMAL(8,2)  NOT NULL,
  calories        DECIMAL(8,2)  NOT NULL,
  protein         DECIMAL(8,2)  NOT NULL,
  carbs           DECIMAL(8,2)  NOT NULL,
  meal_name       TEXT,
  logged_at       TIMESTAMPTZ   NOT NULL DEFAULT now(),
  created_at      TIMESTAMPTZ   NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- C.5  Reports & Statistics
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.monthly_workout_summaries (
  id                    UUID          PRIMARY KEY DEFAULT uuid_generate_v4(),
  trainee_id            UUID          NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  month                 INTEGER       NOT NULL CHECK (month BETWEEN 1 AND 12),
  year                  INTEGER       NOT NULL,
  total_sessions        INTEGER       NOT NULL DEFAULT 0,
  completed_exercises   INTEGER       NOT NULL DEFAULT 0,
  skipped_exercises     INTEGER       NOT NULL DEFAULT 0,
  incomplete_exercises  INTEGER       NOT NULL DEFAULT 0,
  adherence_percentage  DECIMAL(5,2)  NOT NULL DEFAULT 0,
  total_sets            INTEGER       NOT NULL DEFAULT 0,
  total_repetitions     INTEGER       NOT NULL DEFAULT 0,
  created_at            TIMESTAMPTZ   NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ   NOT NULL DEFAULT now(),
  UNIQUE(trainee_id, month, year)
);

CREATE TABLE IF NOT EXISTS public.monthly_nutrition_summaries (
  id                    UUID          PRIMARY KEY DEFAULT uuid_generate_v4(),
  trainee_id            UUID          NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  month                 INTEGER       NOT NULL CHECK (month BETWEEN 1 AND 12),
  year                  INTEGER       NOT NULL,
  avg_daily_calories    DECIMAL(8,2)  NOT NULL DEFAULT 0,
  avg_daily_protein     DECIMAL(8,2)  NOT NULL DEFAULT 0,
  avg_daily_carbs       DECIMAL(8,2)  NOT NULL DEFAULT 0,
  days_with_meals       INTEGER       NOT NULL DEFAULT 0,
  adherence_percentage  DECIMAL(5,2)  NOT NULL DEFAULT 0,
  created_at            TIMESTAMPTZ   NOT NULL DEFAULT now(),
  updated_at            TIMESTAMPTZ   NOT NULL DEFAULT now(),
  UNIQUE(trainee_id, month, year)
);

-- ---------------------------------------------------------------------------
-- C.6  Chat & Notifications
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.conversations (
  id          UUID              PRIMARY KEY DEFAULT uuid_generate_v4(),
  type        conversation_type NOT NULL DEFAULT 'direct',
  name        TEXT,               -- used for group conversations
  created_by  UUID              REFERENCES public.profiles(id),
  created_at  TIMESTAMPTZ       NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ       NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.conversation_members (
  id              UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  conversation_id UUID        NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  user_id         UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  joined_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_read_at    TIMESTAMPTZ,
  UNIQUE(conversation_id, user_id)
);

CREATE TABLE IF NOT EXISTS public.messages (
  id              UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  conversation_id UUID        NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  sender_id       UUID        NOT NULL REFERENCES public.profiles(id),
  content         TEXT        NOT NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.notifications (
  id          UUID              PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id     UUID              NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  type        notification_type NOT NULL,
  title       TEXT              NOT NULL,
  body        TEXT,
  data        JSONB,
  is_read     BOOLEAN           NOT NULL DEFAULT false,
  link        TEXT,              -- URL path to navigate when clicked
  created_at  TIMESTAMPTZ       NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.device_tokens (
  id          UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id     UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  token       TEXT        NOT NULL,
  platform    TEXT        NOT NULL, -- 'web', 'android', 'ios'
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE(user_id, token)
);

-- ---------------------------------------------------------------------------
-- C.7  Progress Tracking
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.progress_photos (
  id            UUID        PRIMARY KEY DEFAULT uuid_generate_v4(),
  trainee_id    UUID        NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  photo_type    photo_type  NOT NULL,
  storage_path  TEXT        NOT NULL,
  month         INTEGER     NOT NULL CHECK (month BETWEEN 1 AND 12),
  year          INTEGER     NOT NULL,
  uploaded_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE(trainee_id, photo_type, month, year)
);

-- ---------------------------------------------------------------------------
-- C.8  User Preferences
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.user_preferences (
  id          UUID    PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  language    TEXT    NOT NULL DEFAULT 'en' CHECK (language IN ('en', 'ar')),
  theme       TEXT    NOT NULL DEFAULT 'light' CHECK (theme IN ('light', 'dark')),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);


-- =============================================================================
-- D. INDEXES
-- =============================================================================

-- Trainer assignments
CREATE INDEX IF NOT EXISTS idx_trainer_assignments_trainer_id  ON public.trainer_assignments(trainer_id);
CREATE INDEX IF NOT EXISTS idx_trainer_assignments_trainee_id  ON public.trainer_assignments(trainee_id);

-- Subscriptions
CREATE INDEX IF NOT EXISTS idx_subscriptions_trainee_id ON public.subscriptions(trainee_id);
CREATE INDEX IF NOT EXISTS idx_subscriptions_status     ON public.subscriptions(status);
CREATE INDEX IF NOT EXISTS idx_subscriptions_end_date   ON public.subscriptions(end_date);

-- Subscription history
CREATE INDEX IF NOT EXISTS idx_subscription_history_subscription_id ON public.subscription_history(subscription_id);
CREATE INDEX IF NOT EXISTS idx_subscription_history_performed_by    ON public.subscription_history(performed_by);

-- Exercises
CREATE INDEX IF NOT EXISTS idx_exercises_created_by ON public.exercises(created_by);

-- Workout plans
CREATE INDEX IF NOT EXISTS idx_workout_plans_trainee_id ON public.workout_plans(trainee_id);
CREATE INDEX IF NOT EXISTS idx_workout_plans_trainer_id ON public.workout_plans(trainer_id);

-- Workout days
CREATE INDEX IF NOT EXISTS idx_workout_days_workout_plan_id ON public.workout_days(workout_plan_id);

-- Workout plan exercises
CREATE INDEX IF NOT EXISTS idx_workout_plan_exercises_workout_day_id ON public.workout_plan_exercises(workout_day_id);
CREATE INDEX IF NOT EXISTS idx_workout_plan_exercises_exercise_id    ON public.workout_plan_exercises(exercise_id);

-- Workout sessions
CREATE INDEX IF NOT EXISTS idx_workout_sessions_trainee_id  ON public.workout_sessions(trainee_id);
CREATE INDEX IF NOT EXISTS idx_workout_sessions_created_at  ON public.workout_sessions(created_at);
CREATE INDEX IF NOT EXISTS idx_workout_sessions_plan_id     ON public.workout_sessions(workout_plan_id);
CREATE INDEX IF NOT EXISTS idx_workout_sessions_day_id      ON public.workout_sessions(workout_day_id);

-- Workout exercise logs
CREATE INDEX IF NOT EXISTS idx_workout_exercise_logs_session_id ON public.workout_exercise_logs(session_id);
CREATE INDEX IF NOT EXISTS idx_workout_exercise_logs_exercise_id ON public.workout_exercise_logs(exercise_id);

-- Workout set logs
CREATE INDEX IF NOT EXISTS idx_workout_set_logs_exercise_log_id ON public.workout_set_logs(exercise_log_id);

-- Foods
CREATE INDEX IF NOT EXISTS idx_foods_created_by ON public.foods(created_by);

-- Diet plans
CREATE INDEX IF NOT EXISTS idx_diet_plans_trainee_id ON public.diet_plans(trainee_id);
CREATE INDEX IF NOT EXISTS idx_diet_plans_trainer_id ON public.diet_plans(trainer_id);

-- Diet plan meals
CREATE INDEX IF NOT EXISTS idx_diet_plan_meals_diet_plan_id ON public.diet_plan_meals(diet_plan_id);

-- Diet meal items
CREATE INDEX IF NOT EXISTS idx_diet_meal_items_meal_id ON public.diet_meal_items(meal_id);
CREATE INDEX IF NOT EXISTS idx_diet_meal_items_food_id ON public.diet_meal_items(food_id);

-- Meal logs
CREATE INDEX IF NOT EXISTS idx_meal_logs_trainee_id           ON public.meal_logs(trainee_id);
CREATE INDEX IF NOT EXISTS idx_meal_logs_trainee_id_logged_at ON public.meal_logs(trainee_id, logged_at);
CREATE INDEX IF NOT EXISTS idx_meal_logs_food_id              ON public.meal_logs(food_id);

-- Monthly summaries
CREATE INDEX IF NOT EXISTS idx_monthly_workout_summaries_trainee_id ON public.monthly_workout_summaries(trainee_id);
CREATE INDEX IF NOT EXISTS idx_monthly_nutrition_summaries_trainee_id ON public.monthly_nutrition_summaries(trainee_id);

-- Conversations
CREATE INDEX IF NOT EXISTS idx_conversation_members_conversation_id ON public.conversation_members(conversation_id);
CREATE INDEX IF NOT EXISTS idx_conversation_members_user_id         ON public.conversation_members(user_id);

-- Messages
CREATE INDEX IF NOT EXISTS idx_messages_conversation_id            ON public.messages(conversation_id);
CREATE INDEX IF NOT EXISTS idx_messages_conversation_id_created_at ON public.messages(conversation_id, created_at);
CREATE INDEX IF NOT EXISTS idx_messages_sender_id                  ON public.messages(sender_id);

-- Notifications
CREATE INDEX IF NOT EXISTS idx_notifications_user_id         ON public.notifications(user_id);
CREATE INDEX IF NOT EXISTS idx_notifications_user_id_is_read ON public.notifications(user_id, is_read);

-- Device tokens
CREATE INDEX IF NOT EXISTS idx_device_tokens_user_id ON public.device_tokens(user_id);

-- Progress photos
CREATE INDEX IF NOT EXISTS idx_progress_photos_trainee_id              ON public.progress_photos(trainee_id);
CREATE INDEX IF NOT EXISTS idx_progress_photos_trainee_id_month_year   ON public.progress_photos(trainee_id, month, year);


-- =============================================================================
-- E. TRIGGER FUNCTIONS & TRIGGERS
-- =============================================================================

-- ---------------------------------------------------------------------------
-- E.1  Generic updated_at trigger function
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.handle_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Apply updated_at trigger to every table that has the column.
DO $$ BEGIN
  -- profiles
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'set_profiles_updated_at') THEN
    CREATE TRIGGER set_profiles_updated_at
      BEFORE UPDATE ON public.profiles
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;

  -- subscriptions
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'set_subscriptions_updated_at') THEN
    CREATE TRIGGER set_subscriptions_updated_at
      BEFORE UPDATE ON public.subscriptions
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;

  -- exercises
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'set_exercises_updated_at') THEN
    CREATE TRIGGER set_exercises_updated_at
      BEFORE UPDATE ON public.exercises
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;

  -- workout_plans
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'set_workout_plans_updated_at') THEN
    CREATE TRIGGER set_workout_plans_updated_at
      BEFORE UPDATE ON public.workout_plans
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;

  -- foods
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'set_foods_updated_at') THEN
    CREATE TRIGGER set_foods_updated_at
      BEFORE UPDATE ON public.foods
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;

  -- diet_plans
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'set_diet_plans_updated_at') THEN
    CREATE TRIGGER set_diet_plans_updated_at
      BEFORE UPDATE ON public.diet_plans
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;

  -- monthly_workout_summaries
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'set_monthly_workout_summaries_updated_at') THEN
    CREATE TRIGGER set_monthly_workout_summaries_updated_at
      BEFORE UPDATE ON public.monthly_workout_summaries
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;

  -- monthly_nutrition_summaries
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'set_monthly_nutrition_summaries_updated_at') THEN
    CREATE TRIGGER set_monthly_nutrition_summaries_updated_at
      BEFORE UPDATE ON public.monthly_nutrition_summaries
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;

  -- conversations
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'set_conversations_updated_at') THEN
    CREATE TRIGGER set_conversations_updated_at
      BEFORE UPDATE ON public.conversations
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;

  -- user_preferences
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'set_user_preferences_updated_at') THEN
    CREATE TRIGGER set_user_preferences_updated_at
      BEFORE UPDATE ON public.user_preferences
      FOR EACH ROW EXECUTE FUNCTION public.handle_updated_at();
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- E.2  Auto-create profile on new auth.users sign-up
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO public.profiles (id, email, full_name, phone, role)
  VALUES (
    NEW.id,
    COALESCE(NEW.email, ''),
    COALESCE(NEW.raw_user_meta_data->>'full_name', ''),
    NEW.raw_user_meta_data->>'phone',
    COALESCE((NEW.raw_user_meta_data->>'role')::user_role, 'trainee')
  );

  -- Create role-specific sub-profile
  IF COALESCE((NEW.raw_user_meta_data->>'role'), 'trainee') = 'trainer' THEN
    INSERT INTO public.trainer_profiles (id) VALUES (NEW.id);
  ELSIF COALESCE((NEW.raw_user_meta_data->>'role'), 'trainee') = 'trainee' THEN
    INSERT INTO public.trainee_profiles (id) VALUES (NEW.id);
  END IF;

  -- Create default preferences
  INSERT INTO public.user_preferences (id) VALUES (NEW.id);

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ---------------------------------------------------------------------------
-- E.3  Prevent non-owners from modifying user roles
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.prevent_role_modification()
RETURNS TRIGGER AS $$
BEGIN
  IF NEW.role IS DISTINCT FROM OLD.role THEN
    -- Allow direct database migrations/bootstrap (auth.uid() IS NULL) or actions by existing owner
    IF auth.uid() IS NOT NULL AND NOT public.is_owner(auth.uid()) THEN
      RAISE EXCEPTION 'Access denied: Users cannot modify their own roles.';
    END IF;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'check_profile_role_update') THEN
    CREATE TRIGGER check_profile_role_update
      BEFORE UPDATE ON public.profiles
      FOR EACH ROW
      EXECUTE FUNCTION public.prevent_role_modification();
  END IF;
END $$;

-- Attach trigger (idempotent via DROP IF EXISTS)
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();


-- =============================================================================
-- F. ROW LEVEL SECURITY
-- =============================================================================

-- Enable RLS on every table.
ALTER TABLE public.profiles                    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.trainer_profiles            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.trainee_profiles            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.trainer_assignments         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subscriptions               ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subscription_history        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.exercises                   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workout_plans               ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workout_days                ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workout_plan_exercises      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workout_sessions            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workout_exercise_logs       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workout_set_logs            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.foods                       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.diet_plans                  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.diet_plan_meals             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.diet_meal_items             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meal_logs                   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.monthly_workout_summaries   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.monthly_nutrition_summaries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.conversations               ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.conversation_members        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.messages                    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.notifications               ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.device_tokens               ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.progress_photos             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_preferences            ENABLE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------------------
-- F.1  profiles
-- ---------------------------------------------------------------------------

-- Everyone authenticated can read profiles (display names, avatars, etc.)
CREATE POLICY profiles_select ON public.profiles
  FOR SELECT USING (true);

-- Users can update their own profile (role change not allowed — enforced by
-- the app layer since column-level RLS is not available, but an extra check
-- via BEFORE UPDATE trigger could be added).
CREATE POLICY profiles_update_own ON public.profiles
  FOR UPDATE USING (auth.uid() = id);

-- Owner can update any profile.
CREATE POLICY profiles_update_owner ON public.profiles
  FOR UPDATE USING (public.is_owner(auth.uid()));

-- Only owner can insert profiles (sign-up trigger inserts via SECURITY DEFINER).
CREATE POLICY profiles_insert_owner ON public.profiles
  FOR INSERT WITH CHECK (public.is_owner(auth.uid()));

-- Owner can delete profiles.
CREATE POLICY profiles_delete_owner ON public.profiles
  FOR DELETE USING (public.is_owner(auth.uid()));

-- ---------------------------------------------------------------------------
-- F.2  trainer_profiles
-- ---------------------------------------------------------------------------

CREATE POLICY trainer_profiles_select ON public.trainer_profiles
  FOR SELECT USING (true);

CREATE POLICY trainer_profiles_update_own ON public.trainer_profiles
  FOR UPDATE USING (auth.uid() = id);

CREATE POLICY trainer_profiles_update_owner ON public.trainer_profiles
  FOR UPDATE USING (public.is_owner(auth.uid()));

CREATE POLICY trainer_profiles_insert ON public.trainer_profiles
  FOR INSERT WITH CHECK (auth.uid() = id OR public.is_owner(auth.uid()));

CREATE POLICY trainer_profiles_delete_owner ON public.trainer_profiles
  FOR DELETE USING (public.is_owner(auth.uid()));

-- ---------------------------------------------------------------------------
-- F.3  trainee_profiles
-- ---------------------------------------------------------------------------

CREATE POLICY trainee_profiles_select ON public.trainee_profiles
  FOR SELECT USING (
    auth.uid() = id
    OR public.is_owner(auth.uid())
    OR public.is_trainer_of(auth.uid(), id)
  );

CREATE POLICY trainee_profiles_update_own ON public.trainee_profiles
  FOR UPDATE USING (auth.uid() = id);

CREATE POLICY trainee_profiles_update_owner ON public.trainee_profiles
  FOR UPDATE USING (public.is_owner(auth.uid()));

CREATE POLICY trainee_profiles_update_trainer ON public.trainee_profiles
  FOR UPDATE USING (public.is_trainer_of(auth.uid(), id));

CREATE POLICY trainee_profiles_insert ON public.trainee_profiles
  FOR INSERT WITH CHECK (auth.uid() = id OR public.is_owner(auth.uid()));

CREATE POLICY trainee_profiles_delete_owner ON public.trainee_profiles
  FOR DELETE USING (public.is_owner(auth.uid()));

-- ---------------------------------------------------------------------------
-- F.4  trainer_assignments
-- ---------------------------------------------------------------------------

-- Owner: full access.
CREATE POLICY trainer_assignments_owner ON public.trainer_assignments
  FOR ALL USING (public.is_owner(auth.uid()));

-- Trainers can view their own assignments.
CREATE POLICY trainer_assignments_trainer_select ON public.trainer_assignments
  FOR SELECT USING (auth.uid() = trainer_id);

-- Trainees can view their own assignment.
CREATE POLICY trainer_assignments_trainee_select ON public.trainer_assignments
  FOR SELECT USING (auth.uid() = trainee_id);

-- ---------------------------------------------------------------------------
-- F.5  subscriptions
-- ---------------------------------------------------------------------------

-- Owner: full CRUD.
CREATE POLICY subscriptions_owner ON public.subscriptions
  FOR ALL USING (public.is_owner(auth.uid()));

-- Trainers can read subscriptions of assigned trainees.
CREATE POLICY subscriptions_trainer_select ON public.subscriptions
  FOR SELECT USING (public.is_trainer_of(auth.uid(), trainee_id));

-- Trainees can read their own subscription.
CREATE POLICY subscriptions_trainee_select ON public.subscriptions
  FOR SELECT USING (auth.uid() = trainee_id);

-- ---------------------------------------------------------------------------
-- F.6  subscription_history
-- ---------------------------------------------------------------------------

CREATE POLICY subscription_history_owner ON public.subscription_history
  FOR ALL USING (public.is_owner(auth.uid()));

CREATE POLICY subscription_history_trainer_select ON public.subscription_history
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.subscriptions s
      WHERE s.id = subscription_id
        AND public.is_trainer_of(auth.uid(), s.trainee_id)
    )
  );

CREATE POLICY subscription_history_trainee_select ON public.subscription_history
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.subscriptions s
      WHERE s.id = subscription_id
        AND s.trainee_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- F.7  exercises
-- ---------------------------------------------------------------------------

-- Everyone can read exercises.
CREATE POLICY exercises_select ON public.exercises
  FOR SELECT USING (true);

-- Owner: full CRUD.
CREATE POLICY exercises_insert_owner ON public.exercises
  FOR INSERT WITH CHECK (public.is_owner(auth.uid()));

CREATE POLICY exercises_update_owner ON public.exercises
  FOR UPDATE USING (public.is_owner(auth.uid()));

CREATE POLICY exercises_delete_owner ON public.exercises
  FOR DELETE USING (public.is_owner(auth.uid()));

-- Trainers can also create exercises.
CREATE POLICY exercises_insert_trainer ON public.exercises
  FOR INSERT WITH CHECK (public.get_user_role(auth.uid()) = 'trainer');

-- Trainers can update exercises they created.
CREATE POLICY exercises_update_trainer ON public.exercises
  FOR UPDATE USING (
    public.get_user_role(auth.uid()) = 'trainer'
    AND auth.uid() = created_by
  );

-- ---------------------------------------------------------------------------
-- F.8  foods
-- ---------------------------------------------------------------------------

-- Everyone can read foods.
CREATE POLICY foods_select ON public.foods
  FOR SELECT USING (true);

-- Owner: full CRUD.
CREATE POLICY foods_insert_owner ON public.foods
  FOR INSERT WITH CHECK (public.is_owner(auth.uid()));

CREATE POLICY foods_update_owner ON public.foods
  FOR UPDATE USING (public.is_owner(auth.uid()));

CREATE POLICY foods_delete_owner ON public.foods
  FOR DELETE USING (public.is_owner(auth.uid()));

-- Trainers can also create foods.
CREATE POLICY foods_insert_trainer ON public.foods
  FOR INSERT WITH CHECK (public.get_user_role(auth.uid()) = 'trainer');

-- Trainers can update foods they created.
CREATE POLICY foods_update_trainer ON public.foods
  FOR UPDATE USING (
    public.get_user_role(auth.uid()) = 'trainer'
    AND auth.uid() = created_by
  );

-- ---------------------------------------------------------------------------
-- F.9  workout_plans
-- ---------------------------------------------------------------------------

-- Owner can read all workout plans.
CREATE POLICY workout_plans_owner_select ON public.workout_plans
  FOR SELECT USING (public.is_owner(auth.uid()));

-- Trainers can CRUD for their assigned trainees.
CREATE POLICY workout_plans_trainer_select ON public.workout_plans
  FOR SELECT USING (public.is_trainer_of(auth.uid(), trainee_id));

CREATE POLICY workout_plans_trainer_insert ON public.workout_plans
  FOR INSERT WITH CHECK (
    public.is_trainer_of(auth.uid(), trainee_id)
    AND auth.uid() = trainer_id
  );

CREATE POLICY workout_plans_trainer_update ON public.workout_plans
  FOR UPDATE USING (public.is_trainer_of(auth.uid(), trainee_id));

CREATE POLICY workout_plans_trainer_delete ON public.workout_plans
  FOR DELETE USING (public.is_trainer_of(auth.uid(), trainee_id));

-- Trainees can read their own plans.
CREATE POLICY workout_plans_trainee_select ON public.workout_plans
  FOR SELECT USING (auth.uid() = trainee_id);

-- ---------------------------------------------------------------------------
-- F.10  workout_days
-- ---------------------------------------------------------------------------

-- Owner can read all.
CREATE POLICY workout_days_owner_select ON public.workout_days
  FOR SELECT USING (public.is_owner(auth.uid()));

-- Trainers can CRUD for plans they manage (via the parent workout_plan).
CREATE POLICY workout_days_trainer_select ON public.workout_days
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.workout_plans wp
      WHERE wp.id = workout_plan_id
        AND public.is_trainer_of(auth.uid(), wp.trainee_id)
    )
  );

CREATE POLICY workout_days_trainer_insert ON public.workout_days
  FOR INSERT WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.workout_plans wp
      WHERE wp.id = workout_plan_id
        AND public.is_trainer_of(auth.uid(), wp.trainee_id)
    )
  );

CREATE POLICY workout_days_trainer_update ON public.workout_days
  FOR UPDATE USING (
    EXISTS (
      SELECT 1 FROM public.workout_plans wp
      WHERE wp.id = workout_plan_id
        AND public.is_trainer_of(auth.uid(), wp.trainee_id)
    )
  );

CREATE POLICY workout_days_trainer_delete ON public.workout_days
  FOR DELETE USING (
    EXISTS (
      SELECT 1 FROM public.workout_plans wp
      WHERE wp.id = workout_plan_id
        AND public.is_trainer_of(auth.uid(), wp.trainee_id)
    )
  );

-- Trainees can read their own workout days.
CREATE POLICY workout_days_trainee_select ON public.workout_days
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.workout_plans wp
      WHERE wp.id = workout_plan_id AND wp.trainee_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- F.11  workout_plan_exercises
-- ---------------------------------------------------------------------------

-- Owner can read all.
CREATE POLICY workout_plan_exercises_owner_select ON public.workout_plan_exercises
  FOR SELECT USING (public.is_owner(auth.uid()));

-- Trainers can CRUD via the parent workout_day → workout_plan.
CREATE POLICY workout_plan_exercises_trainer_select ON public.workout_plan_exercises
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.workout_days wd
      JOIN public.workout_plans wp ON wp.id = wd.workout_plan_id
      WHERE wd.id = workout_day_id
        AND public.is_trainer_of(auth.uid(), wp.trainee_id)
    )
  );

CREATE POLICY workout_plan_exercises_trainer_insert ON public.workout_plan_exercises
  FOR INSERT WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.workout_days wd
      JOIN public.workout_plans wp ON wp.id = wd.workout_plan_id
      WHERE wd.id = workout_day_id
        AND public.is_trainer_of(auth.uid(), wp.trainee_id)
    )
  );

CREATE POLICY workout_plan_exercises_trainer_update ON public.workout_plan_exercises
  FOR UPDATE USING (
    EXISTS (
      SELECT 1 FROM public.workout_days wd
      JOIN public.workout_plans wp ON wp.id = wd.workout_plan_id
      WHERE wd.id = workout_day_id
        AND public.is_trainer_of(auth.uid(), wp.trainee_id)
    )
  );

CREATE POLICY workout_plan_exercises_trainer_delete ON public.workout_plan_exercises
  FOR DELETE USING (
    EXISTS (
      SELECT 1 FROM public.workout_days wd
      JOIN public.workout_plans wp ON wp.id = wd.workout_plan_id
      WHERE wd.id = workout_day_id
        AND public.is_trainer_of(auth.uid(), wp.trainee_id)
    )
  );

-- Trainees can read their own.
CREATE POLICY workout_plan_exercises_trainee_select ON public.workout_plan_exercises
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.workout_days wd
      JOIN public.workout_plans wp ON wp.id = wd.workout_plan_id
      WHERE wd.id = workout_day_id AND wp.trainee_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- F.12  workout_sessions
-- ---------------------------------------------------------------------------

-- Trainers can read sessions of assigned trainees.
CREATE POLICY workout_sessions_trainer_select ON public.workout_sessions
  FOR SELECT USING (public.is_trainer_of(auth.uid(), trainee_id));

-- Owner can read all sessions.
CREATE POLICY workout_sessions_owner_select ON public.workout_sessions
  FOR SELECT USING (public.is_owner(auth.uid()));

-- Trainees can CRUD their own sessions.
CREATE POLICY workout_sessions_trainee_select ON public.workout_sessions
  FOR SELECT USING (auth.uid() = trainee_id);

CREATE POLICY workout_sessions_trainee_insert ON public.workout_sessions
  FOR INSERT WITH CHECK (auth.uid() = trainee_id);

CREATE POLICY workout_sessions_trainee_update ON public.workout_sessions
  FOR UPDATE USING (auth.uid() = trainee_id);

CREATE POLICY workout_sessions_trainee_delete ON public.workout_sessions
  FOR DELETE USING (auth.uid() = trainee_id);

-- ---------------------------------------------------------------------------
-- F.13  workout_exercise_logs
-- ---------------------------------------------------------------------------

-- Owner can read all.
CREATE POLICY workout_exercise_logs_owner_select ON public.workout_exercise_logs
  FOR SELECT USING (public.is_owner(auth.uid()));

-- Trainers can read logs for assigned trainees.
CREATE POLICY workout_exercise_logs_trainer_select ON public.workout_exercise_logs
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.workout_sessions ws
      WHERE ws.id = session_id
        AND public.is_trainer_of(auth.uid(), ws.trainee_id)
    )
  );

-- Trainees can CRUD their own.
CREATE POLICY workout_exercise_logs_trainee_select ON public.workout_exercise_logs
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.workout_sessions ws
      WHERE ws.id = session_id AND ws.trainee_id = auth.uid()
    )
  );

CREATE POLICY workout_exercise_logs_trainee_insert ON public.workout_exercise_logs
  FOR INSERT WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.workout_sessions ws
      WHERE ws.id = session_id AND ws.trainee_id = auth.uid()
    )
  );

CREATE POLICY workout_exercise_logs_trainee_update ON public.workout_exercise_logs
  FOR UPDATE USING (
    EXISTS (
      SELECT 1 FROM public.workout_sessions ws
      WHERE ws.id = session_id AND ws.trainee_id = auth.uid()
    )
  );

CREATE POLICY workout_exercise_logs_trainee_delete ON public.workout_exercise_logs
  FOR DELETE USING (
    EXISTS (
      SELECT 1 FROM public.workout_sessions ws
      WHERE ws.id = session_id AND ws.trainee_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- F.14  workout_set_logs
-- ---------------------------------------------------------------------------

-- Owner can read all.
CREATE POLICY workout_set_logs_owner_select ON public.workout_set_logs
  FOR SELECT USING (public.is_owner(auth.uid()));

-- Trainers can read logs for assigned trainees.
CREATE POLICY workout_set_logs_trainer_select ON public.workout_set_logs
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.workout_exercise_logs wel
      JOIN public.workout_sessions ws ON ws.id = wel.session_id
      WHERE wel.id = exercise_log_id
        AND public.is_trainer_of(auth.uid(), ws.trainee_id)
    )
  );

-- Trainees can CRUD their own.
CREATE POLICY workout_set_logs_trainee_select ON public.workout_set_logs
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.workout_exercise_logs wel
      JOIN public.workout_sessions ws ON ws.id = wel.session_id
      WHERE wel.id = exercise_log_id AND ws.trainee_id = auth.uid()
    )
  );

CREATE POLICY workout_set_logs_trainee_insert ON public.workout_set_logs
  FOR INSERT WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.workout_exercise_logs wel
      JOIN public.workout_sessions ws ON ws.id = wel.session_id
      WHERE wel.id = exercise_log_id AND ws.trainee_id = auth.uid()
    )
  );

CREATE POLICY workout_set_logs_trainee_update ON public.workout_set_logs
  FOR UPDATE USING (
    EXISTS (
      SELECT 1 FROM public.workout_exercise_logs wel
      JOIN public.workout_sessions ws ON ws.id = wel.session_id
      WHERE wel.id = exercise_log_id AND ws.trainee_id = auth.uid()
    )
  );

CREATE POLICY workout_set_logs_trainee_delete ON public.workout_set_logs
  FOR DELETE USING (
    EXISTS (
      SELECT 1 FROM public.workout_exercise_logs wel
      JOIN public.workout_sessions ws ON ws.id = wel.session_id
      WHERE wel.id = exercise_log_id AND ws.trainee_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- F.15  diet_plans
-- ---------------------------------------------------------------------------

-- Owner can read all.
CREATE POLICY diet_plans_owner_select ON public.diet_plans
  FOR SELECT USING (public.is_owner(auth.uid()));

-- Trainers can CRUD for assigned trainees.
CREATE POLICY diet_plans_trainer_select ON public.diet_plans
  FOR SELECT USING (public.is_trainer_of(auth.uid(), trainee_id));

CREATE POLICY diet_plans_trainer_insert ON public.diet_plans
  FOR INSERT WITH CHECK (
    public.is_trainer_of(auth.uid(), trainee_id)
    AND auth.uid() = trainer_id
  );

CREATE POLICY diet_plans_trainer_update ON public.diet_plans
  FOR UPDATE USING (public.is_trainer_of(auth.uid(), trainee_id));

CREATE POLICY diet_plans_trainer_delete ON public.diet_plans
  FOR DELETE USING (public.is_trainer_of(auth.uid(), trainee_id));

-- Trainees can read their own.
CREATE POLICY diet_plans_trainee_select ON public.diet_plans
  FOR SELECT USING (auth.uid() = trainee_id);

-- ---------------------------------------------------------------------------
-- F.16  diet_plan_meals
-- ---------------------------------------------------------------------------

-- Owner can read all.
CREATE POLICY diet_plan_meals_owner_select ON public.diet_plan_meals
  FOR SELECT USING (public.is_owner(auth.uid()));

-- Trainers: CRUD via parent diet_plan.
CREATE POLICY diet_plan_meals_trainer_select ON public.diet_plan_meals
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.diet_plans dp
      WHERE dp.id = diet_plan_id
        AND public.is_trainer_of(auth.uid(), dp.trainee_id)
    )
  );

CREATE POLICY diet_plan_meals_trainer_insert ON public.diet_plan_meals
  FOR INSERT WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.diet_plans dp
      WHERE dp.id = diet_plan_id
        AND public.is_trainer_of(auth.uid(), dp.trainee_id)
    )
  );

CREATE POLICY diet_plan_meals_trainer_update ON public.diet_plan_meals
  FOR UPDATE USING (
    EXISTS (
      SELECT 1 FROM public.diet_plans dp
      WHERE dp.id = diet_plan_id
        AND public.is_trainer_of(auth.uid(), dp.trainee_id)
    )
  );

CREATE POLICY diet_plan_meals_trainer_delete ON public.diet_plan_meals
  FOR DELETE USING (
    EXISTS (
      SELECT 1 FROM public.diet_plans dp
      WHERE dp.id = diet_plan_id
        AND public.is_trainer_of(auth.uid(), dp.trainee_id)
    )
  );

-- Trainees can read their own.
CREATE POLICY diet_plan_meals_trainee_select ON public.diet_plan_meals
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.diet_plans dp
      WHERE dp.id = diet_plan_id AND dp.trainee_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- F.17  diet_meal_items
-- ---------------------------------------------------------------------------

-- Owner can read all.
CREATE POLICY diet_meal_items_owner_select ON public.diet_meal_items
  FOR SELECT USING (public.is_owner(auth.uid()));

-- Trainers: CRUD via parent chain meal → diet_plan.
CREATE POLICY diet_meal_items_trainer_select ON public.diet_meal_items
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.diet_plan_meals dpm
      JOIN public.diet_plans dp ON dp.id = dpm.diet_plan_id
      WHERE dpm.id = meal_id
        AND public.is_trainer_of(auth.uid(), dp.trainee_id)
    )
  );

CREATE POLICY diet_meal_items_trainer_insert ON public.diet_meal_items
  FOR INSERT WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.diet_plan_meals dpm
      JOIN public.diet_plans dp ON dp.id = dpm.diet_plan_id
      WHERE dpm.id = meal_id
        AND public.is_trainer_of(auth.uid(), dp.trainee_id)
    )
  );

CREATE POLICY diet_meal_items_trainer_update ON public.diet_meal_items
  FOR UPDATE USING (
    EXISTS (
      SELECT 1 FROM public.diet_plan_meals dpm
      JOIN public.diet_plans dp ON dp.id = dpm.diet_plan_id
      WHERE dpm.id = meal_id
        AND public.is_trainer_of(auth.uid(), dp.trainee_id)
    )
  );

CREATE POLICY diet_meal_items_trainer_delete ON public.diet_meal_items
  FOR DELETE USING (
    EXISTS (
      SELECT 1 FROM public.diet_plan_meals dpm
      JOIN public.diet_plans dp ON dp.id = dpm.diet_plan_id
      WHERE dpm.id = meal_id
        AND public.is_trainer_of(auth.uid(), dp.trainee_id)
    )
  );

-- Trainees can read their own.
CREATE POLICY diet_meal_items_trainee_select ON public.diet_meal_items
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.diet_plan_meals dpm
      JOIN public.diet_plans dp ON dp.id = dpm.diet_plan_id
      WHERE dpm.id = meal_id AND dp.trainee_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- F.18  meal_logs
-- CRITICAL: Owner CANNOT access meal logs.
-- ---------------------------------------------------------------------------

-- Trainers can read logs for assigned trainees.
CREATE POLICY meal_logs_trainer_select ON public.meal_logs
  FOR SELECT USING (public.is_trainer_of(auth.uid(), trainee_id));

-- Trainees can CRUD their own.
CREATE POLICY meal_logs_trainee_select ON public.meal_logs
  FOR SELECT USING (auth.uid() = trainee_id);

CREATE POLICY meal_logs_trainee_insert ON public.meal_logs
  FOR INSERT WITH CHECK (auth.uid() = trainee_id);

CREATE POLICY meal_logs_trainee_update ON public.meal_logs
  FOR UPDATE USING (auth.uid() = trainee_id);

CREATE POLICY meal_logs_trainee_delete ON public.meal_logs
  FOR DELETE USING (auth.uid() = trainee_id);

-- ---------------------------------------------------------------------------
-- F.19  progress_photos
-- CRITICAL: Owner CANNOT access progress photos — enforced at DB level.
-- ---------------------------------------------------------------------------

-- Only the assigned trainer can read.
CREATE POLICY progress_photos_trainer_select ON public.progress_photos
  FOR SELECT USING (public.is_trainer_of(auth.uid(), trainee_id));

-- Trainees can CRUD their own.
CREATE POLICY progress_photos_trainee_select ON public.progress_photos
  FOR SELECT USING (auth.uid() = trainee_id);

CREATE POLICY progress_photos_trainee_insert ON public.progress_photos
  FOR INSERT WITH CHECK (auth.uid() = trainee_id);

CREATE POLICY progress_photos_trainee_update ON public.progress_photos
  FOR UPDATE USING (auth.uid() = trainee_id);

CREATE POLICY progress_photos_trainee_delete ON public.progress_photos
  FOR DELETE USING (auth.uid() = trainee_id);

-- ---------------------------------------------------------------------------
-- F.20  monthly_workout_summaries
-- ---------------------------------------------------------------------------

-- Owner can read all.
CREATE POLICY monthly_workout_summaries_owner_select ON public.monthly_workout_summaries
  FOR SELECT USING (public.is_owner(auth.uid()));

-- Owner can insert/update for aggregate jobs.
CREATE POLICY monthly_workout_summaries_owner_insert ON public.monthly_workout_summaries
  FOR INSERT WITH CHECK (public.is_owner(auth.uid()));

CREATE POLICY monthly_workout_summaries_owner_update ON public.monthly_workout_summaries
  FOR UPDATE USING (public.is_owner(auth.uid()));

-- Trainers can read for assigned trainees.
CREATE POLICY monthly_workout_summaries_trainer_select ON public.monthly_workout_summaries
  FOR SELECT USING (public.is_trainer_of(auth.uid(), trainee_id));

-- Trainees can read their own.
CREATE POLICY monthly_workout_summaries_trainee_select ON public.monthly_workout_summaries
  FOR SELECT USING (auth.uid() = trainee_id);

-- ---------------------------------------------------------------------------
-- F.21  monthly_nutrition_summaries
-- ---------------------------------------------------------------------------

-- Owner can read all.
CREATE POLICY monthly_nutrition_summaries_owner_select ON public.monthly_nutrition_summaries
  FOR SELECT USING (public.is_owner(auth.uid()));

CREATE POLICY monthly_nutrition_summaries_owner_insert ON public.monthly_nutrition_summaries
  FOR INSERT WITH CHECK (public.is_owner(auth.uid()));

CREATE POLICY monthly_nutrition_summaries_owner_update ON public.monthly_nutrition_summaries
  FOR UPDATE USING (public.is_owner(auth.uid()));

-- Trainers can read for assigned trainees.
CREATE POLICY monthly_nutrition_summaries_trainer_select ON public.monthly_nutrition_summaries
  FOR SELECT USING (public.is_trainer_of(auth.uid(), trainee_id));

-- Trainees can read their own.
CREATE POLICY monthly_nutrition_summaries_trainee_select ON public.monthly_nutrition_summaries
  FOR SELECT USING (auth.uid() = trainee_id);

-- ---------------------------------------------------------------------------
-- F.22  conversations
-- ---------------------------------------------------------------------------

-- Users can only see conversations they are a member of.
CREATE POLICY conversations_select ON public.conversations
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.conversation_members cm
      WHERE cm.conversation_id = id AND cm.user_id = auth.uid()
    )
  );

-- Any authenticated user can create a conversation.
CREATE POLICY conversations_insert ON public.conversations
  FOR INSERT WITH CHECK (auth.uid() = created_by);

-- Members can update (e.g. rename group chat).
CREATE POLICY conversations_update ON public.conversations
  FOR UPDATE USING (
    EXISTS (
      SELECT 1 FROM public.conversation_members cm
      WHERE cm.conversation_id = id AND cm.user_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- F.23  conversation_members
-- ---------------------------------------------------------------------------

-- Users can see members of conversations they belong to.
CREATE POLICY conversation_members_select ON public.conversation_members
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.conversation_members cm
      WHERE cm.conversation_id = conversation_id AND cm.user_id = auth.uid()
    )
  );

-- Conversation creator or owner can add members.
CREATE POLICY conversation_members_insert ON public.conversation_members
  FOR INSERT WITH CHECK (
    auth.uid() = user_id
    OR public.is_owner(auth.uid())
    OR EXISTS (
      SELECT 1 FROM public.conversations c
      WHERE c.id = conversation_id AND c.created_by = auth.uid()
    )
  );

-- Users can remove themselves; owner can remove anyone.
CREATE POLICY conversation_members_delete ON public.conversation_members
  FOR DELETE USING (
    auth.uid() = user_id
    OR public.is_owner(auth.uid())
  );

-- Members can update their own record (e.g. last_read_at).
CREATE POLICY conversation_members_update ON public.conversation_members
  FOR UPDATE USING (auth.uid() = user_id);

-- ---------------------------------------------------------------------------
-- F.24  messages
-- ---------------------------------------------------------------------------

-- Users can read messages in conversations they belong to.
CREATE POLICY messages_select ON public.messages
  FOR SELECT USING (
    EXISTS (
      SELECT 1 FROM public.conversation_members cm
      WHERE cm.conversation_id = conversation_id AND cm.user_id = auth.uid()
    )
  );

-- Users can send messages to conversations they belong to.
CREATE POLICY messages_insert ON public.messages
  FOR INSERT WITH CHECK (
    auth.uid() = sender_id
    AND EXISTS (
      SELECT 1 FROM public.conversation_members cm
      WHERE cm.conversation_id = conversation_id AND cm.user_id = auth.uid()
    )
  );

-- ---------------------------------------------------------------------------
-- F.25  notifications
-- ---------------------------------------------------------------------------

-- Users can only see their own notifications.
CREATE POLICY notifications_select ON public.notifications
  FOR SELECT USING (auth.uid() = user_id);

-- System or owner can create notifications (via service role or SECURITY DEFINER functions).
-- For RLS we allow any authenticated user to insert (server-side functions handle this).
CREATE POLICY notifications_insert ON public.notifications
  FOR INSERT WITH CHECK (true);

-- Users can mark their own notifications as read.
CREATE POLICY notifications_update ON public.notifications
  FOR UPDATE USING (auth.uid() = user_id);

-- Users can delete their own notifications.
CREATE POLICY notifications_delete ON public.notifications
  FOR DELETE USING (auth.uid() = user_id);

-- ---------------------------------------------------------------------------
-- F.26  device_tokens
-- ---------------------------------------------------------------------------

-- Users can only manage their own device tokens.
CREATE POLICY device_tokens_select ON public.device_tokens
  FOR SELECT USING (auth.uid() = user_id);

CREATE POLICY device_tokens_insert ON public.device_tokens
  FOR INSERT WITH CHECK (auth.uid() = user_id);

CREATE POLICY device_tokens_update ON public.device_tokens
  FOR UPDATE USING (auth.uid() = user_id);

CREATE POLICY device_tokens_delete ON public.device_tokens
  FOR DELETE USING (auth.uid() = user_id);

-- ---------------------------------------------------------------------------
-- F.27  user_preferences
-- ---------------------------------------------------------------------------

-- Users can only read/write their own preferences.
CREATE POLICY user_preferences_select ON public.user_preferences
  FOR SELECT USING (auth.uid() = id);

CREATE POLICY user_preferences_insert ON public.user_preferences
  FOR INSERT WITH CHECK (auth.uid() = id);

CREATE POLICY user_preferences_update ON public.user_preferences
  FOR UPDATE USING (auth.uid() = id);


-- =============================================================================
-- END OF MIGRATION
-- =============================================================================
