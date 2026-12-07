-- =============================================================================
-- GymGenie — Backend Automation & Data Retention Migration
-- =============================================================================
-- This file defines scheduled routines, idempotent batch processors, and
-- data retention policies matching Section 10 of the GymGenie SRS.
--
-- Execution Order:
--   1. Subscription Expiration Processor (deactivates expired trainees)
--   2. Monthly Workout Summary Generator (aggregates 30-day logs into summary)
--   3. Monthly Nutrition Summary Generator (aggregates 30-day meal logs)
--   4. Detailed 30-Day Data Pruner (prunes messages, logs older than 30 days)
--   5. Progress Photo Rotator (cleans up previous months' photos)
--   6. Year-End Summary Pruner (cleans up prior calendar year summaries)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. Subscription Expiration Processor
-- -----------------------------------------------------------------------------
-- Finds active or paused subscriptions whose end_date has passed (< CURRENT_DATE).
-- Marks them as 'expired' and deactivates the corresponding trainee account.
CREATE OR REPLACE FUNCTION public.process_subscription_expirations()
RETURNS INTEGER AS $$
DECLARE
  v_count INTEGER := 0;
  r RECORD;
BEGIN
  FOR r IN
    SELECT s.id, s.trainee_id, s.end_date, s.status
    FROM public.subscriptions s
    WHERE s.status IN ('active', 'paused')
      AND s.end_date < CURRENT_DATE
  LOOP
    -- Update subscription status to expired
    UPDATE public.subscriptions
    SET status = 'expired', updated_at = now()
    WHERE id = r.id;

    -- Deactivate the trainee profile so they cannot access the system
    UPDATE public.profiles
    SET is_active = false, updated_at = now()
    WHERE id = r.trainee_id;

    -- Record audit history
    INSERT INTO public.subscription_history (
      subscription_id,
      action,
      previous_status,
      new_status,
      performed_by,
      notes
    ) VALUES (
      r.id,
      'expired',
      r.status,
      'expired',
      r.trainee_id,
      'Automated expiration: end_date reached without renewal'
    );

    -- Issue in-app notification to trainee
    INSERT INTO public.notifications (
      user_id,
      type,
      title,
      body,
      is_read
    ) VALUES (
      r.trainee_id,
      'subscription_expired',
      'Subscription Expired',
      'Your gym subscription has expired. Please contact the Gym Owner to renew your membership.',
      false
    );

    v_count := v_count + 1;
  END LOOP;

  RETURN v_count;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- -----------------------------------------------------------------------------
-- 2. Monthly Workout Summary Generator
-- -----------------------------------------------------------------------------
-- MUST run BEFORE deleting detailed workout records.
-- Aggregates sessions, sets, and repetitions performed during the specified month.
CREATE OR REPLACE FUNCTION public.generate_monthly_workout_summaries(
  p_year INTEGER DEFAULT EXTRACT(YEAR FROM CURRENT_DATE)::INTEGER,
  p_month INTEGER DEFAULT EXTRACT(MONTH FROM CURRENT_DATE)::INTEGER
)
RETURNS INTEGER AS $$
DECLARE
  v_count INTEGER := 0;
  r RECORD;
  v_start_date TIMESTAMPTZ;
  v_end_date TIMESTAMPTZ;
  v_total_sessions INTEGER;
  v_completed_ex INTEGER;
  v_skipped_ex INTEGER;
  v_incomplete_ex INTEGER;
  v_total_sets INTEGER;
  v_total_reps INTEGER;
  v_adherence NUMERIC(5,2);
  v_total_ex INTEGER;
BEGIN
  v_start_date := make_timestamptz(p_year, p_month, 1, 0, 0, 0, 'UTC');
  v_end_date := v_start_date + interval '1 month';

  -- Loop through all active trainees who had sessions in this period
  FOR r IN
    SELECT DISTINCT trainee_id
    FROM public.workout_sessions
    WHERE started_at >= v_start_date AND started_at < v_end_date
  LOOP
    -- Count total sessions
    SELECT COUNT(*)
    INTO v_total_sessions
    FROM public.workout_sessions
    WHERE trainee_id = r.trainee_id
      AND started_at >= v_start_date AND started_at < v_end_date;

    -- Count completed, skipped, incomplete exercises
    SELECT
      COALESCE(COUNT(*) FILTER (WHERE wel.status = 'completed'), 0),
      COALESCE(COUNT(*) FILTER (WHERE wel.status = 'skipped'), 0),
      COALESCE(COUNT(*) FILTER (WHERE wel.status = 'incomplete'), 0)
    INTO v_completed_ex, v_skipped_ex, v_incomplete_ex
    FROM public.workout_exercise_logs wel
    JOIN public.workout_sessions ws ON ws.id = wel.session_id
    WHERE ws.trainee_id = r.trainee_id
      AND ws.started_at >= v_start_date AND ws.started_at < v_end_date;

    -- Count total completed sets & reps
    SELECT
      COALESCE(COUNT(*), 0),
      COALESCE(SUM(COALESCE(wsl.actual_repetitions, wsl.target_repetitions, 0)), 0)
    INTO v_total_sets, v_total_reps
    FROM public.workout_set_logs wsl
    JOIN public.workout_exercise_logs wel ON wel.id = wsl.exercise_log_id
    JOIN public.workout_sessions ws ON ws.id = wel.session_id
    WHERE ws.trainee_id = r.trainee_id
      AND wsl.is_completed = true
      AND ws.started_at >= v_start_date AND ws.started_at < v_end_date;

    v_total_ex := v_completed_ex + v_skipped_ex + v_incomplete_ex;
    IF v_total_ex > 0 THEN
      v_adherence := ROUND((v_completed_ex::NUMERIC / v_total_ex::NUMERIC) * 100, 2);
    ELSE
      v_adherence := 0;
    END IF;

    -- Upsert into monthly_workout_summaries
    INSERT INTO public.monthly_workout_summaries (
      trainee_id,
      month,
      year,
      total_sessions,
      completed_exercises,
      skipped_exercises,
      incomplete_exercises,
      adherence_percentage,
      total_sets,
      total_repetitions,
      updated_at
    ) VALUES (
      r.trainee_id,
      p_month,
      p_year,
      v_total_sessions,
      v_completed_ex,
      v_skipped_ex,
      v_incomplete_ex,
      v_adherence,
      v_total_sets,
      v_total_reps,
      now()
    )
    ON CONFLICT (trainee_id, month, year)
    DO UPDATE SET
      total_sessions = EXCLUDED.total_sessions,
      completed_exercises = EXCLUDED.completed_exercises,
      skipped_exercises = EXCLUDED.skipped_exercises,
      incomplete_exercises = EXCLUDED.incomplete_exercises,
      adherence_percentage = EXCLUDED.adherence_percentage,
      total_sets = EXCLUDED.total_sets,
      total_repetitions = EXCLUDED.total_repetitions,
      updated_at = now();

    v_count := v_count + 1;
  END LOOP;

  RETURN v_count;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- -----------------------------------------------------------------------------
-- 3. Monthly Nutrition Summary Generator
-- -----------------------------------------------------------------------------
-- MUST run BEFORE deleting detailed meal logs.
CREATE OR REPLACE FUNCTION public.generate_monthly_nutrition_summaries(
  p_year INTEGER DEFAULT EXTRACT(YEAR FROM CURRENT_DATE)::INTEGER,
  p_month INTEGER DEFAULT EXTRACT(MONTH FROM CURRENT_DATE)::INTEGER
)
RETURNS INTEGER AS $$
DECLARE
  v_count INTEGER := 0;
  r RECORD;
  v_start_date TIMESTAMPTZ;
  v_end_date TIMESTAMPTZ;
  v_days_with_meals INTEGER;
  v_avg_calories NUMERIC(8,2);
  v_avg_protein NUMERIC(8,2);
  v_avg_carbs NUMERIC(8,2);
  v_adherence NUMERIC(5,2);
  v_days_in_month INTEGER;
BEGIN
  v_start_date := make_timestamptz(p_year, p_month, 1, 0, 0, 0, 'UTC');
  v_end_date := v_start_date + interval '1 month';
  v_days_in_month := EXTRACT(DAY FROM (v_end_date - interval '1 day'))::INTEGER;

  FOR r IN
    SELECT DISTINCT trainee_id
    FROM public.meal_logs
    WHERE logged_at >= v_start_date AND logged_at < v_end_date
  LOOP
    -- Calculate days on which meals were recorded
    SELECT COUNT(DISTINCT DATE(logged_at))
    INTO v_days_with_meals
    FROM public.meal_logs
    WHERE trainee_id = r.trainee_id
      AND logged_at >= v_start_date AND logged_at < v_end_date;

    -- Calculate daily averages across the active days
    SELECT
      COALESCE(ROUND(SUM(calories) / NULLIF(v_days_with_meals, 0), 2), 0),
      COALESCE(ROUND(SUM(protein) / NULLIF(v_days_with_meals, 0), 2), 0),
      COALESCE(ROUND(SUM(carbs) / NULLIF(v_days_with_meals, 0), 2), 0)
    INTO v_avg_calories, v_avg_protein, v_avg_carbs
    FROM public.meal_logs
    WHERE trainee_id = r.trainee_id
      AND logged_at >= v_start_date AND logged_at < v_end_date;

    IF v_days_in_month > 0 THEN
      v_adherence := ROUND((v_days_with_meals::NUMERIC / v_days_in_month::NUMERIC) * 100, 2);
    ELSE
      v_adherence := 0;
    END IF;

    -- Upsert summary
    INSERT INTO public.monthly_nutrition_summaries (
      trainee_id,
      month,
      year,
      avg_daily_calories,
      avg_daily_protein,
      avg_daily_carbs,
      days_with_meals,
      adherence_percentage,
      updated_at
    ) VALUES (
      r.trainee_id,
      p_month,
      p_year,
      v_avg_calories,
      v_avg_protein,
      v_avg_carbs,
      v_days_with_meals,
      v_adherence,
      now()
    )
    ON CONFLICT (trainee_id, month, year)
    DO UPDATE SET
      avg_daily_calories = EXCLUDED.avg_daily_calories,
      avg_daily_protein = EXCLUDED.avg_daily_protein,
      avg_daily_carbs = EXCLUDED.avg_daily_carbs,
      days_with_meals = EXCLUDED.days_with_meals,
      adherence_percentage = EXCLUDED.adherence_percentage,
      updated_at = now();

    v_count := v_count + 1;
  END LOOP;

  RETURN v_count;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- -----------------------------------------------------------------------------
-- 4. 30-Day Data Pruner
-- -----------------------------------------------------------------------------
-- Permanently deletes records that are older than 30 days based on their creation/sending timestamp:
--   - Text messages
--   - Detailed workout set logs & exercise logs
--   - Actual meal logs
-- Never deletes workout_plans or diet_plans!
CREATE OR REPLACE FUNCTION public.cleanup_detailed_logs()
RETURNS TABLE(
  deleted_messages INTEGER,
  deleted_meal_logs INTEGER,
  deleted_workout_logs INTEGER
) AS $$
DECLARE
  v_cutoff TIMESTAMPTZ := now() - interval '30 days';
  v_msgs INTEGER := 0;
  v_meals INTEGER := 0;
  v_exercises INTEGER := 0;
BEGIN
  -- 1. Delete messages older than 30 days
  WITH deleted AS (
    DELETE FROM public.messages
    WHERE created_at < v_cutoff
    RETURNING id
  )
  SELECT COUNT(*)::INTEGER INTO v_msgs FROM deleted;

  -- 2. Delete actual meal logs older than 30 days
  WITH deleted AS (
    DELETE FROM public.meal_logs
    WHERE logged_at < v_cutoff
    RETURNING id
  )
  SELECT COUNT(*)::INTEGER INTO v_meals FROM deleted;

  -- 3. Delete workout sessions older than 30 days (cascades to exercise_logs & set_logs)
  WITH deleted AS (
    DELETE FROM public.workout_sessions
    WHERE created_at < v_cutoff
    RETURNING id
  )
  SELECT COUNT(*)::INTEGER INTO v_exercises FROM deleted;

  RETURN QUERY SELECT v_msgs, v_meals, v_exercises;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- -----------------------------------------------------------------------------
-- 5. Progress Photos Rotation Cleaner
-- -----------------------------------------------------------------------------
-- Keeps only the current month's photos. Prunes entries from previous months.
CREATE OR REPLACE FUNCTION public.cleanup_progress_photos()
RETURNS INTEGER AS $$
DECLARE
  v_current_month INTEGER := EXTRACT(MONTH FROM CURRENT_DATE)::INTEGER;
  v_current_year INTEGER := EXTRACT(YEAR FROM CURRENT_DATE)::INTEGER;
  v_deleted INTEGER := 0;
BEGIN
  WITH deleted AS (
    DELETE FROM public.progress_photos
    WHERE year < v_current_year
       OR (year = v_current_year AND month < v_current_month)
    RETURNING id
  )
  SELECT COUNT(*)::INTEGER INTO v_deleted FROM deleted;

  RETURN v_deleted;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- -----------------------------------------------------------------------------
-- 6. Year-End Summary Pruner
-- -----------------------------------------------------------------------------
-- Runs at year-end (December 31 / January 1).
-- Prunes summaries from previous calendar years (year < current_year).
CREATE OR REPLACE FUNCTION public.cleanup_year_end_summaries()
RETURNS TABLE(
  deleted_workout_summaries INTEGER,
  deleted_nutrition_summaries INTEGER
) AS $$
DECLARE
  v_current_year INTEGER := EXTRACT(YEAR FROM CURRENT_DATE)::INTEGER;
  v_w INTEGER := 0;
  v_n INTEGER := 0;
BEGIN
  WITH deleted AS (
    DELETE FROM public.monthly_workout_summaries
    WHERE year < v_current_year
    RETURNING id
  )
  SELECT COUNT(*)::INTEGER INTO v_w FROM deleted;

  WITH deleted AS (
    DELETE FROM public.monthly_nutrition_summaries
    WHERE year < v_current_year
    RETURNING id
  )
  SELECT COUNT(*)::INTEGER INTO v_n FROM deleted;

  RETURN QUERY SELECT v_w, v_n;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- -----------------------------------------------------------------------------
-- 7. Master Daily Maintenance Routine
-- -----------------------------------------------------------------------------
-- Coordinates all automated maintenance jobs in the exact required sequence:
-- 1. Expire subscriptions & deactivate accounts
-- 2. Update monthly workout & nutrition summaries from detailed logs
-- 3. Delete detailed records older than 30 days
-- 4. Rotate progress photos
-- 5. If January 1st, prune previous year's summaries.
CREATE OR REPLACE FUNCTION public.run_daily_maintenance()
RETURNS JSONB AS $$
DECLARE
  v_expired_subs INTEGER;
  v_workout_sums INTEGER;
  v_nutrition_sums INTEGER;
  v_pruned_records RECORD;
  v_rotated_photos INTEGER;
  v_year_end RECORD;
BEGIN
  -- Step 1: Process subscription expirations
  v_expired_subs := public.process_subscription_expirations();

  -- Step 2: Generate monthly summaries before pruning
  v_workout_sums := public.generate_monthly_workout_summaries();
  v_nutrition_sums := public.generate_monthly_nutrition_summaries();

  -- Step 3: Prune 30-day logs
  SELECT * INTO v_pruned_records FROM public.cleanup_detailed_logs();

  -- Step 4: Rotate progress photos
  v_rotated_photos := public.cleanup_progress_photos();

  -- Step 5: Year-end summary cleanup
  SELECT * INTO v_year_end FROM public.cleanup_year_end_summaries();

  RETURN jsonb_build_object(
    'status', 'success',
    'timestamp', now(),
    'expired_subscriptions', v_expired_subs,
    'workout_summaries_updated', v_workout_sums,
    'nutrition_summaries_updated', v_nutrition_sums,
    'deleted_messages', v_pruned_records.deleted_messages,
    'deleted_meal_logs', v_pruned_records.deleted_meal_logs,
    'deleted_workout_logs', v_pruned_records.deleted_workout_logs,
    'rotated_progress_photos', v_rotated_photos,
    'pruned_previous_year_workout_summaries', v_year_end.deleted_workout_summaries,
    'pruned_previous_year_nutrition_summaries', v_year_end.deleted_nutrition_summaries
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

