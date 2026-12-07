# GymGenie — Data Retention & Automated Deletion Policy

GymGenie implements a strict data retention and privacy schedule as specified in SRS Section 10 and Prompt Section 17.

---

## 1. Data Retention Matrix

| Data Type | Retention Period | Deletion Mechanism | Preserved Attributes |
|---|---|---|---|
| **Text Messages** | Exactly 30 days | Scheduled backend job (`cleanup_detailed_logs`) | None (messages purged from DB) |
| **Detailed Workout Performance Logs** | 30 rolling days | Scheduled backend job (`cleanup_detailed_logs`) | Aggregated into `monthly_workout_summaries` before deletion |
| **Actual Meal Logs** | 30 rolling days | Scheduled backend job (`cleanup_detailed_logs`) | Aggregated into `monthly_nutrition_summaries` before deletion |
| **Monthly Workout Summaries** | Until end of calendar year (Dec 31) | Year-end maintenance (`cleanup_year_end_summaries`) | Total sessions, completed/skipped/incomplete exercises, adherence %, sets, reps |
| **Monthly Nutrition Summaries** | Until end of calendar year (Dec 31) | Year-end maintenance (`cleanup_year_end_summaries`) | Average daily calories, protein, carbs, active days, adherence % |
| **Progress Photos** | Current month only | Monthly rotation (`cleanup_progress_photos`) | Replaced upon start of new month |
| **Profile Pictures** | Latest picture only | Storage replace & remove prior file | Single active image per user |
| **Workout Plans** | Permanent (no auto-deletion) | Manual trainer deletion only | Complete plan structure, days, exercises, sets, reps |
| **Assigned Nutrition Plans** | Permanent (no auto-deletion) | Manual trainer deletion only | Daily meals, food items, targets |

---

## 2. Retention Processing Rules

1. **Pre-Deletion Summary Aggregation:**
   - Detailed workout logs and meal logs are **never** deleted before `generate_monthly_workout_summaries` and `generate_monthly_nutrition_summaries` have executed.
   - This ensures statistical tracking remains intact for the rest of the calendar year even after granular logs are purged.

2. **Plan Preservation:**
   - Deleting detailed workout records does **not** modify or delete original workout plans (`workout_plans`, `workout_days`, `workout_plan_exercises`).
   - Deleting meal logs does **not** modify or delete assigned nutrition plans (`diet_plans`, `diet_plan_meals`, `diet_meal_items`).

3. **Subscription Expiration:**
   - Any subscription whose `end_date < CURRENT_DATE` is immediately transitioned from `active`/`paused` to `expired`.
   - The associated trainee account (`profiles.is_active`) is automatically set to `false`.

4. **Progress Photo Rotation:**
   - The table `progress_photos` enforces `UNIQUE(trainee_id, photo_type, month, year)`.
   - Photos with `year < CURRENT_YEAR` or `month < CURRENT_MONTH` are automatically cleaned up.

---

## 3. Scheduling Configuration

The automated maintenance runs via the master PostgreSQL procedure:
```sql
SELECT public.run_daily_maintenance();
```

### Option A: Supabase `pg_cron` (Recommended)
Run in the Supabase SQL editor:
```sql
-- Schedule to run every day at 00:05 UTC
SELECT cron.schedule(
  'gymgenie-daily-maintenance',
  '5 0 * * *',
  $$ SELECT public.run_daily_maintenance(); $$
);
```

### Option B: Supabase Edge Function with Vercel Cron
Configure `vercel.json`:
```json
{
  "crons": [
    {
      "path": "/api/maintenance",
      "schedule": "5 0 * * *"
    }
  ]
}
```
Or trigger the Edge Function at:
`https://<project-ref>.supabase.co/functions/v1/scheduled-maintenance` with `Authorization: Bearer <CRON_SECRET>`.

