# GymGenie — Implementation Decisions & Architectural Assumptions

This document formalizes the pending business rules and architecture assumptions identified in the Software Requirements Specification (SRS) Section 16 and Prompt Section 24. All business rules are centralized and configurable.

---

## 1. Trainee Access During Paused Subscriptions
- **Policy:** Read-only access (`ALLOW_READ_ONLY_PAUSED = true`).
- **Behavior:**
  - Trainees with a `paused` subscription can still log in and view their current workout plans, nutrition plans, and historical logs.
  - New workout executions and meal log creations are blocked while status is `paused`.
  - The subscription countdown continues normally as specified by the SRS.
  - An `expired` or `cancelled` subscription immediately deactivates the account and blocks login.

## 2. Monthly Workout Performance & Weight Retention
- **Policy:** SRS-specified summary metrics only.
- **Detailed Retention:** Raw sets, reps, and weights logs (`workout_exercise_logs` and `workout_set_logs`) are retained for 30 rolling days.
- **Monthly Summaries:** Retained in `monthly_workout_summaries` until December 31 of the calendar year:
  - Total workout sessions
  - Completed exercises count
  - Skipped exercises count
  - Incomplete exercises count
  - Workout schedule adherence percentage
  - Total completed sets
  - Total completed repetitions
- **Note:** Raw individual set weights are pruned after 30 days; strength progression between recent weeks is monitored via the 30-day detailed logs.

## 3. End-of-Year Summary Deletion
- **Policy:** Calendar Year End (`December 31, 23:59:59 UTC`).
- **Behavior:**
  - Monthly workout and nutrition summaries are retained for all prior months of the active calendar year.
  - A scheduled automated backend job runs at year-end (or January 1 00:00 UTC) to archive/prune previous calendar year summaries (`year < current_year`).

## 4. Nutritional Calculation & Food Metrics
- **Policy:** Stored per 100 grams (`per_100g`).
- **Calculation Formulation:**
  $$\text{Calories} = \frac{\text{quantity\_grams}}{100} \times \text{calories\_per\_100g}$$
  $$\text{Protein} = \frac{\text{quantity\_grams}}{100} \times \text{protein\_per\_100g}$$
  $$\text{Carbohydrates} = \frac{\text{quantity\_grams}}{100} \times \text{carbs\_per\_100g}$$
- **Nutritional Adherence:** Calculated by comparing consumed macros/calories to daily targets set by the assigned trainer.

## 5. Progress Photos Security & Retention
- **Strict Role Isolation:**
  - Stored in Supabase Storage bucket `progress-photos`.
  - Database table `progress_photos` enforces RLS:
    - **Trainee:** Can view and insert their own current month's photos.
    - **Assigned Trainer:** Can view photos of their assigned trainees only.
    - **Gym Owner:** **Zero access** (enforced by RLS returning false for `is_owner(auth.uid())`).
  - Monthly rotation: Retains current month's photos only; when the month increments, photos from prior months are replaced/cleaned up.

## 6. Realtime Chat & Retention
- **Retention:** Exactly 30 rolling days based on `created_at`.
- **Content:** Text messages only. Attachments (images/videos/files) are strictly prohibited per SRS.
- **Access:** Direct conversations (Trainer-Trainee, Owner-Trainer) and Owner-created group chats for participating trainers.

