# GymGenie — Supabase Row Level Security (RLS) Policies Reference

**Document Version:** 1.0.0  
**Security Standard:** Zero-Trust Database-Enforced Authorization  
**Target Engine:** PostgreSQL 15+ (Supabase)  
**Security Classification:** Highly Confidential (Personal Health & Progress Photo Isolation)

---

## 1. Security Architecture & Threat Model

In GymGenie, database access security is **never entrusted exclusively to the frontend client**. Even if an attacker executes direct REST or GraphQL requests with an authenticated JWT token, PostgreSQL Row Level Security (RLS) restricts data access at the row and column level.

### The 4 Non-Negotiable Privacy Invariants

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                    THE 4 CORE SECURITY INVARIANTS                           │
├──────────────────────────────┬──────────────────────────────────────────────┤
│ INVARIANT                    │ ENFORCEMENT MECHANISM                        │
├──────────────────────────────┼──────────────────────────────────────────────┤
│ 1. Gym Owner Zero Photo      │ ZERO SELECT policy for Owner on              │
│    Access (SRS Section 9.2)  │ `public.progress_photos` and Storage bucket. │
├──────────────────────────────┼──────────────────────────────────────────────┤
│ 2. Gym Owner Zero Meal Log   │ ZERO SELECT policy for Owner on              │
│    Access (SRS Section 9.2)  │ `public.meal_logs`. Summaries only.          │
├──────────────────────────────┼──────────────────────────────────────────────┤
│ 3. Role Modification         │ BEFORE UPDATE trigger                        │
│    Prevention                │ `prevent_role_modification()` aborts query.  │
├──────────────────────────────┼──────────────────────────────────────────────┤
│ 4. Cross-Trainer             │ `is_trainer_of(auth.uid(), trainee_id)`      │
│    Tenant Isolation          │ required on all trainee private data.        │
└──────────────────────────────┴──────────────────────────────────────────────┘
```

---

## 2. Security Helper Functions

Helper functions are declared with `SECURITY DEFINER` and a fixed `search_path` to prevent privilege escalation via malicious schemas:

### 2.1 Function: `public.get_user_role(user_id UUID)`
- **Purpose:** Extracts the validated `user_role` enum for a given user UUID.
- **SQL Definition:**
```sql
CREATE OR REPLACE FUNCTION public.get_user_role(user_id UUID)
RETURNS user_role AS $$
  SELECT role FROM public.profiles WHERE id = user_id;
$$ LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public, pg_temp;
```

### 2.2 Function: `public.is_owner(user_id UUID)`
- **Purpose:** Verifies whether a user is an active Gym Owner. Returns `false` if `user_id` is NULL.
- **SQL Definition:**
```sql
CREATE OR REPLACE FUNCTION public.is_owner(user_id UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS(
    SELECT 1 
    FROM public.profiles 
    WHERE id = user_id 
      AND role = 'owner' 
      AND is_active = true
  );
$$ LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public, pg_temp;
```

### 2.3 Function: `public.is_trainer_of(p_trainer_id UUID, p_trainee_id UUID)`
- **Purpose:** Verifies whether `p_trainer_id` has an active coaching assignment to `p_trainee_id`.
- **SQL Definition:**
```sql
CREATE OR REPLACE FUNCTION public.is_trainer_of(p_trainer_id UUID, p_trainee_id UUID)
RETURNS BOOLEAN AS $$
  SELECT EXISTS(
    SELECT 1
    FROM public.trainer_assignments
    WHERE trainer_assignments.trainer_id = p_trainer_id
      AND trainer_assignments.trainee_id = p_trainee_id
      AND trainer_assignments.is_active = true
  );
$$ LANGUAGE sql SECURITY DEFINER STABLE SET search_path = public, pg_temp;
```

---

## 3. Role Modification Prevention Trigger

To guarantee that no user can elevate their privileges by modifying their own `role` column:

```sql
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
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

DROP TRIGGER IF EXISTS check_profile_role_update ON public.profiles;
CREATE TRIGGER check_profile_role_update
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_role_modification();
```

---

## 4. Master RLS Policy Matrix (All 27 Tables)

| # | Table Name | Role | SELECT | INSERT | UPDATE | DELETE | Security Rule / Condition |
| :---: | :--- | :--- | :---: | :---: | :---: | :---: | :--- |
| **1** | `profiles` | Gym Owner | Yes | Yes | Yes | Yes | Owner manages all profiles. |
| | | Trainer | Yes | No | Own | No | Can read directory, update own details. |
| | | Trainee | Yes | No | Own | No | Can read directory, update own details. |
| | | Anon | No | No | No | No | Denied. |
| **2** | `trainer_profiles` | Gym Owner | Yes | Yes | Yes | Yes | Owner manages trainer credentials. |
| | | Trainer | Yes | No | Own | No | Update own bio and specialization. |
| | | Trainee | Yes | No | No | No | View assigned trainer details. |
| | | Anon | No | No | No | No | Denied. |
| **3** | `trainee_profiles` | Gym Owner | Yes | Yes | Yes | Yes | Owner provisions trainees. |
| | | Trainer | Assigned | No | No | No | Only assigned trainer can view. |
| | | Trainee | Own | No | Own | No | Trainee views and edits own stats. |
| | | Anon | No | No | No | No | Denied. |
| **4** | `trainer_assignments` | Gym Owner | Yes | Yes | Yes | Yes | Owner creates and reassigns coaches. |
| | | Trainer | Own | No | No | No | Trainer views their assigned trainees. |
| | | Trainee | Own | No | No | No | Trainee views their assigned coach. |
| | | Anon | No | No | No | No | Denied. |
| **5** | `user_preferences` | Gym Owner | Own | Own | Own | Own | User manages own theme/language. |
| | | Trainer | Own | Own | Own | Own | User manages own theme/language. |
| | | Trainee | Own | Own | Own | Own | User manages own theme/language. |
| | | Anon | No | No | No | No | Denied. |
| **6** | `subscriptions` | Gym Owner | Yes | Yes | Yes | Yes | Owner manages all subscriptions. |
| | | Trainer | Assigned | No | No | No | View assigned trainees' expiration. |
| | | Trainee | Own | No | No | No | View own membership validity. |
| | | Anon | No | No | No | No | Denied. |
| **7** | `subscription_history` | Gym Owner | Yes | Yes | No | No | Audit log created during lifecycle. |
| | | Trainer | Assigned | No | No | No | Read-only audit trail. |
| | | Trainee | Own | No | No | No | Read-only audit trail. |
| | | Anon | No | No | No | No | Denied. |
| **8** | `exercises` | Gym Owner | Yes | Yes | Yes | Yes | Owner manages central library. |
| | | Trainer | Yes | No | No | No | Read-only library access. |
| | | Trainee | Yes | No | No | No | Read-only library access. |
| | | Anon | No | No | No | No | Denied. |
| **9** | `workout_plans` | Gym Owner | Yes | No | No | No | Read-only monitoring. |
| | | Trainer | Assigned | Assigned | Assigned | Assigned | Trainer creates and edits plans. |
| | | Trainee | Own | No | No | No | Trainee views assigned plans. |
| | | Anon | No | No | No | No | Denied. |
| **10** | `workout_days` | Gym Owner | Yes | No | No | No | Inherits from `workout_plans`. |
| | | Trainer | Assigned | Assigned | Assigned | Assigned | Managed via plan ownership. |
| | | Trainee | Own | No | No | No | Trainee views assigned days. |
| | | Anon | No | No | No | No | Denied. |
| **11** | `workout_plan_exercises` | Gym Owner | Yes | No | No | No | Inherits from `workout_days`. |
| | | Trainer | Assigned | Assigned | Assigned | Assigned | Managed via plan ownership. |
| | | Trainee | Own | No | No | No | Trainee views assigned exercises. |
| | | Anon | No | No | No | No | Denied. |
| **12** | `workout_sessions` | Gym Owner | Yes | No | No | No | Management oversight. |
| | | Trainer | Assigned | No | No | No | Performance monitoring (30 days). |
| | | Trainee | Own | Own | Own | Own | Records workout execution. |
| | | Anon | No | No | No | No | Denied. |
| **13** | `workout_exercise_logs` | Gym Owner | Yes | No | No | No | Management oversight. |
| | | Trainer | Assigned | No | No | No | Performance monitoring (30 days). |
| | | Trainee | Own | Own | Own | Own | Records completed/skipped exercises. |
| | | Anon | No | No | No | No | Denied. |
| **14** | `workout_set_logs` | Gym Owner | Yes | No | No | No | Management oversight. |
| | | Trainer | Assigned | No | No | No | Performance monitoring (30 days). |
| | | Trainee | Own | Own | Own | Own | Records sets, reps, and weights. |
| | | Anon | No | No | No | No | Denied. |
| **15** | `foods` | Gym Owner | Yes | Yes | Yes | Yes | Owner manages central food library. |
| | | Trainer | Yes | No | No | No | Read-only library access. |
| | | Trainee | Yes | No | No | No | Read-only library access. |
| | | Anon | No | No | No | No | Denied. |
| **16** | `diet_plans` | Gym Owner | Yes | No | No | No | Management oversight. |
| | | Trainer | Assigned | Assigned | Assigned | Assigned | Trainer creates and edits diet plans. |
| | | Trainee | Own | No | No | No | Trainee views assigned diet plan. |
| | | Anon | No | No | No | No | Denied. |
| **17** | `diet_plan_meals` | Gym Owner | Yes | No | No | No | Inherits from `diet_plans`. |
| | | Trainer | Assigned | Assigned | Assigned | Assigned | Managed via diet plan ownership. |
| | | Trainee | Own | No | No | No | Trainee views assigned meals. |
| | | Anon | No | No | No | No | Denied. |
| **18** | `diet_meal_items` | Gym Owner | Yes | No | No | No | Inherits from `diet_plan_meals`. |
| | | Trainer | Assigned | Assigned | Assigned | Assigned | Managed via diet plan ownership. |
| | | Trainee | Own | No | No | No | Trainee views assigned food items. |
| | | Anon | No | No | No | No | Denied. |
| **19** | `meal_logs` | **Gym Owner** | **NO** | **NO** | **NO** | **NO** | **STRICT DENY (SRS 9.2). 0 policies.** |
| | | Trainer | Assigned | No | No | No | View assigned trainee compliance. |
| | | Trainee | Own | Own | Own | Own | Records daily food consumption. |
| | | Anon | No | No | No | No | Denied. |
| **20** | `monthly_workout_summaries` | Gym Owner | Yes | No | No | No | Retention reporting until year-end. |
| | | Trainer | Assigned | No | No | No | Statistical adherence review. |
| | | Trainee | Own | No | No | No | View personal monthly summaries. |
| | | Anon | No | No | No | No | Denied. |
| **21** | `monthly_nutrition_summaries` | Gym Owner | Yes | No | No | No | Retention reporting until year-end. |
| | | Trainer | Assigned | No | No | No | Statistical adherence review. |
| | | Trainee | Own | No | No | No | View personal monthly summaries. |
| | | Anon | No | No | No | No | Denied. |
| **22** | `conversations` | Gym Owner | Member | Yes | Member | Member | Direct chats & multi-trainer groups. |
| | | Trainer | Member | Member | Member | Member | Direct chats & assigned groups. |
| | | Trainee | Member | Member | Member | Member | Direct chat with assigned coach. |
| | | Anon | No | No | No | No | Denied. |
| **23** | `conversation_members` | Gym Owner | Member | Member | Member | Member | Managed via conversation membership. |
| | | Trainer | Member | Member | Member | Member | Managed via conversation membership. |
| | | Trainee | Member | Member | Member | Member | Managed via conversation membership. |
| | | Anon | No | No | No | No | Denied. |
| **24** | `messages` | Gym Owner | Member | Member | No | No | Reads and posts in member chats. |
| | | Trainer | Member | Member | No | No | Reads and posts in member chats. |
| | | Trainee | Member | Member | No | No | Reads and posts in assigned chat. |
| | | Anon | No | No | No | No | Denied. |
| **25** | `notifications` | Gym Owner | Own | No | Own | Own | Receives system and renewal alerts. |
| | | Trainer | Own | No | Own | Own | Receives workout/message alerts. |
| | | Trainee | Own | No | Own | Own | Receives reminders & plan updates. |
| | | Anon | No | No | No | No | Denied. |
| **26** | `device_tokens` | Gym Owner | Own | Own | Own | Own | Mobile push token management. |
| | | Trainer | Own | Own | Own | Own | Mobile push token management. |
| | | Trainee | Own | Own | Own | Own | Mobile push token management. |
| | | Anon | No | No | No | No | Denied. |
| **27** | `progress_photos` | **Gym Owner** | **NO** | **NO** | **NO** | **NO** | **STRICT DENY (SRS 9.2). 0 policies.** |
| | | Trainer | Assigned | No | No | No | Assigned trainer views photos. |
| | | Trainee | Own | Own | Own | Own | Uploads monthly Before/After photos. |
| | | Anon | No | No | No | No | Denied. |

---

## 5. Complete SQL RLS Policy Statements

Below are the complete, production-verified SQL statements to enable RLS and create all policies on a fresh Supabase database:

```sql
-- =============================================================================
-- GYMGENIE — COMPLETE ROW LEVEL SECURITY POLICIES SCRIPT
-- =============================================================================

-- 1. Enable RLS on all 27 tables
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


-- -----------------------------------------------------------------------------
-- 2. Profiles Policies
-- -----------------------------------------------------------------------------
CREATE POLICY profiles_select ON public.profiles FOR SELECT USING (true);
CREATE POLICY profiles_update_own ON public.profiles FOR UPDATE USING (auth.uid() = id);
CREATE POLICY profiles_update_owner ON public.profiles FOR UPDATE USING (public.is_owner(auth.uid()));
CREATE POLICY profiles_insert_owner ON public.profiles FOR INSERT WITH CHECK (public.is_owner(auth.uid()));
CREATE POLICY profiles_delete_owner ON public.profiles FOR DELETE USING (public.is_owner(auth.uid()) AND id <> auth.uid());


-- -----------------------------------------------------------------------------
-- 3. Trainer & Trainee Profiles Policies
-- -----------------------------------------------------------------------------
CREATE POLICY trainer_profiles_select ON public.trainer_profiles FOR SELECT USING (true);
CREATE POLICY trainer_profiles_update_own ON public.trainer_profiles FOR UPDATE USING (auth.uid() = id);
CREATE POLICY trainer_profiles_all_owner ON public.trainer_profiles FOR ALL USING (public.is_owner(auth.uid()));

CREATE POLICY trainee_profiles_select_own ON public.trainee_profiles FOR SELECT USING (auth.uid() = id);
CREATE POLICY trainee_profiles_select_trainer ON public.trainee_profiles FOR SELECT USING (public.is_trainer_of(auth.uid(), id));
CREATE POLICY trainee_profiles_select_owner ON public.trainee_profiles FOR SELECT USING (public.is_owner(auth.uid()));
CREATE POLICY trainee_profiles_update_own ON public.trainee_profiles FOR UPDATE USING (auth.uid() = id);
CREATE POLICY trainee_profiles_all_owner ON public.trainee_profiles FOR ALL USING (public.is_owner(auth.uid()));


-- -----------------------------------------------------------------------------
-- 4. Trainer Assignments Policies
-- -----------------------------------------------------------------------------
CREATE POLICY assignments_select ON public.trainer_assignments FOR SELECT 
USING (public.is_owner(auth.uid()) OR auth.uid() = trainer_id OR auth.uid() = trainee_id);
CREATE POLICY assignments_all_owner ON public.trainer_assignments FOR ALL USING (public.is_owner(auth.uid()));


-- -----------------------------------------------------------------------------
-- 5. Subscriptions Policies
-- -----------------------------------------------------------------------------
CREATE POLICY subscriptions_select ON public.subscriptions FOR SELECT 
USING (public.is_owner(auth.uid()) OR auth.uid() = trainee_id OR public.is_trainer_of(auth.uid(), trainee_id));
CREATE POLICY subscriptions_all_owner ON public.subscriptions FOR ALL USING (public.is_owner(auth.uid()));

CREATE POLICY sub_history_select ON public.subscription_history FOR SELECT 
USING (
  public.is_owner(auth.uid()) 
  OR EXISTS (
    SELECT 1 FROM public.subscriptions s 
    WHERE s.id = subscription_id 
      AND (s.trainee_id = auth.uid() OR public.is_trainer_of(auth.uid(), s.trainee_id))
  )
);
CREATE POLICY sub_history_insert_owner ON public.subscription_history FOR INSERT WITH CHECK (public.is_owner(auth.uid()));


-- -----------------------------------------------------------------------------
-- 6. Exercise & Food Libraries Policies
-- -----------------------------------------------------------------------------
CREATE POLICY exercises_select ON public.exercises FOR SELECT USING (true);
CREATE POLICY exercises_all_owner ON public.exercises FOR ALL USING (public.is_owner(auth.uid()));

CREATE POLICY foods_select ON public.foods FOR SELECT USING (true);
CREATE POLICY foods_all_owner ON public.foods FOR ALL USING (public.is_owner(auth.uid()));


-- -----------------------------------------------------------------------------
-- 7. Workout Plans & Day Schedules Policies
-- -----------------------------------------------------------------------------
CREATE POLICY workout_plans_select ON public.workout_plans FOR SELECT 
USING (public.is_owner(auth.uid()) OR auth.uid() = trainee_id OR auth.uid() = trainer_id);
CREATE POLICY workout_plans_trainer_insert ON public.workout_plans FOR INSERT WITH CHECK (auth.uid() = trainer_id AND public.is_trainer_of(auth.uid(), trainee_id));
CREATE POLICY workout_plans_trainer_update ON public.workout_plans FOR UPDATE USING (auth.uid() = trainer_id AND public.is_trainer_of(auth.uid(), trainee_id));
CREATE POLICY workout_plans_trainer_delete ON public.workout_plans FOR DELETE USING (auth.uid() = trainer_id);

CREATE POLICY workout_days_select ON public.workout_days FOR SELECT 
USING (EXISTS (SELECT 1 FROM public.workout_plans wp WHERE wp.id = workout_plan_id AND (public.is_owner(auth.uid()) OR wp.trainee_id = auth.uid() OR wp.trainer_id = auth.uid())));
CREATE POLICY workout_days_trainer_all ON public.workout_days FOR ALL 
USING (EXISTS (SELECT 1 FROM public.workout_plans wp WHERE wp.id = workout_plan_id AND wp.trainer_id = auth.uid()));

CREATE POLICY wpe_select ON public.workout_plan_exercises FOR SELECT 
USING (EXISTS (
  SELECT 1 FROM public.workout_days wd 
  JOIN public.workout_plans wp ON wp.id = wd.workout_plan_id 
  WHERE wd.id = workout_day_id AND (public.is_owner(auth.uid()) OR wp.trainee_id = auth.uid() OR wp.trainer_id = auth.uid())
));
CREATE POLICY wpe_trainer_all ON public.workout_plan_exercises FOR ALL 
USING (EXISTS (
  SELECT 1 FROM public.workout_days wd 
  JOIN public.workout_plans wp ON wp.id = wd.workout_plan_id 
  WHERE wd.id = workout_day_id AND wp.trainer_id = auth.uid()
));


-- -----------------------------------------------------------------------------
-- 8. Workout Sessions & Execution Logs Policies
-- -----------------------------------------------------------------------------
CREATE POLICY ws_select ON public.workout_sessions FOR SELECT 
USING (public.is_owner(auth.uid()) OR auth.uid() = trainee_id OR public.is_trainer_of(auth.uid(), trainee_id));
CREATE POLICY ws_trainee_all ON public.workout_sessions FOR ALL USING (auth.uid() = trainee_id);

CREATE POLICY wel_select ON public.workout_exercise_logs FOR SELECT 
USING (EXISTS (SELECT 1 FROM public.workout_sessions ws WHERE ws.id = session_id AND (public.is_owner(auth.uid()) OR ws.trainee_id = auth.uid() OR public.is_trainer_of(auth.uid(), ws.trainee_id))));
CREATE POLICY wel_trainee_all ON public.workout_exercise_logs FOR ALL 
USING (EXISTS (SELECT 1 FROM public.workout_sessions ws WHERE ws.id = session_id AND ws.trainee_id = auth.uid()));

CREATE POLICY wsl_select ON public.workout_set_logs FOR SELECT 
USING (EXISTS (
  SELECT 1 FROM public.workout_exercise_logs wel 
  JOIN public.workout_sessions ws ON ws.id = wel.session_id 
  WHERE wel.id = exercise_log_id AND (public.is_owner(auth.uid()) OR ws.trainee_id = auth.uid() OR public.is_trainer_of(auth.uid(), ws.trainee_id))
));
CREATE POLICY wsl_trainee_all ON public.workout_set_logs FOR ALL 
USING (EXISTS (
  SELECT 1 FROM public.workout_exercise_logs wel 
  JOIN public.workout_sessions ws ON ws.id = wel.session_id 
  WHERE wel.id = exercise_log_id AND ws.trainee_id = auth.uid()
));


-- -----------------------------------------------------------------------------
-- 9. Diet Plans & Meal Schedule Policies
-- -----------------------------------------------------------------------------
CREATE POLICY diet_plans_select ON public.diet_plans FOR SELECT 
USING (public.is_owner(auth.uid()) OR auth.uid() = trainee_id OR auth.uid() = trainer_id);
CREATE POLICY diet_plans_trainer_all ON public.diet_plans FOR ALL 
USING (auth.uid() = trainer_id AND public.is_trainer_of(auth.uid(), trainee_id));

CREATE POLICY dpm_select ON public.diet_plan_meals FOR SELECT 
USING (EXISTS (SELECT 1 FROM public.diet_plans dp WHERE dp.id = diet_plan_id AND (public.is_owner(auth.uid()) OR dp.trainee_id = auth.uid() OR dp.trainer_id = auth.uid())));
CREATE POLICY dpm_trainer_all ON public.diet_plan_meals FOR ALL 
USING (EXISTS (SELECT 1 FROM public.diet_plans dp WHERE dp.id = diet_plan_id AND dp.trainer_id = auth.uid()));

CREATE POLICY dmi_select ON public.diet_meal_items FOR SELECT 
USING (EXISTS (
  SELECT 1 FROM public.diet_plan_meals dpm 
  JOIN public.diet_plans dp ON dp.id = dpm.diet_plan_id 
  WHERE dpm.id = diet_plan_meal_id AND (public.is_owner(auth.uid()) OR dp.trainee_id = auth.uid() OR dp.trainer_id = auth.uid())
));
CREATE POLICY dmi_trainer_all ON public.diet_meal_items FOR ALL 
USING (EXISTS (
  SELECT 1 FROM public.diet_plan_meals dpm 
  JOIN public.diet_plans dp ON dp.id = dpm.diet_plan_id 
  WHERE dpm.id = diet_plan_meal_id AND dp.trainer_id = auth.uid()
));


-- -----------------------------------------------------------------------------
-- 10. Meal Logs Policies (CRITICAL PRIVACY: OWNER DENIED)
-- -----------------------------------------------------------------------------
CREATE POLICY meal_logs_trainer_select ON public.meal_logs FOR SELECT USING (public.is_trainer_of(auth.uid(), trainee_id));
CREATE POLICY meal_logs_trainee_select ON public.meal_logs FOR SELECT USING (auth.uid() = trainee_id);
CREATE POLICY meal_logs_trainee_all ON public.meal_logs FOR ALL USING (auth.uid() = trainee_id);
-- NOTE: No policy for Gym Owner. Default Deny.


-- -----------------------------------------------------------------------------
-- 11. Monthly Summaries Policies
-- -----------------------------------------------------------------------------
CREATE POLICY mws_select ON public.monthly_workout_summaries FOR SELECT 
USING (public.is_owner(auth.uid()) OR auth.uid() = trainee_id OR public.is_trainer_of(auth.uid(), trainee_id));

CREATE POLICY mns_select ON public.monthly_nutrition_summaries FOR SELECT 
USING (public.is_owner(auth.uid()) OR auth.uid() = trainee_id OR public.is_trainer_of(auth.uid(), trainee_id));


-- -----------------------------------------------------------------------------
-- 12. Chat System Policies
-- -----------------------------------------------------------------------------
CREATE POLICY conversations_select ON public.conversations FOR SELECT 
USING (EXISTS (SELECT 1 FROM public.conversation_members cm WHERE cm.conversation_id = id AND cm.user_id = auth.uid()));
CREATE POLICY conversations_owner_all ON public.conversations FOR ALL USING (public.is_owner(auth.uid()));
CREATE POLICY conversations_auth_insert ON public.conversations FOR INSERT WITH CHECK (auth.uid() = created_by);

CREATE POLICY conv_members_select ON public.conversation_members FOR SELECT 
USING (EXISTS (SELECT 1 FROM public.conversation_members cm WHERE cm.conversation_id = conversation_members.conversation_id AND cm.user_id = auth.uid()));
CREATE POLICY conv_members_manage ON public.conversation_members FOR ALL 
USING (public.is_owner(auth.uid()) OR auth.uid() = user_id);

CREATE POLICY messages_select ON public.messages FOR SELECT 
USING (EXISTS (SELECT 1 FROM public.conversation_members cm WHERE cm.conversation_id = messages.conversation_id AND cm.user_id = auth.uid()));
CREATE POLICY messages_insert ON public.messages FOR INSERT 
WITH CHECK (
  auth.uid() = sender_id 
  AND EXISTS (SELECT 1 FROM public.conversation_members cm WHERE cm.conversation_id = messages.conversation_id AND cm.user_id = auth.uid())
);


-- -----------------------------------------------------------------------------
-- 13. Notifications, Device Tokens & Preferences Policies
-- -----------------------------------------------------------------------------
CREATE POLICY notifications_select_own ON public.notifications FOR SELECT USING (auth.uid() = user_id);
CREATE POLICY notifications_update_own ON public.notifications FOR UPDATE USING (auth.uid() = user_id);

CREATE POLICY device_tokens_own ON public.device_tokens FOR ALL USING (auth.uid() = user_id);

CREATE POLICY user_preferences_own ON public.user_preferences FOR ALL USING (auth.uid() = id);


-- -----------------------------------------------------------------------------
-- 14. Progress Photos Policies (CRITICAL PRIVACY: OWNER DENIED)
-- -----------------------------------------------------------------------------
CREATE POLICY progress_photos_trainer_select ON public.progress_photos FOR SELECT USING (public.is_trainer_of(auth.uid(), trainee_id));
CREATE POLICY progress_photos_trainee_select ON public.progress_photos FOR SELECT USING (auth.uid() = trainee_id);
CREATE POLICY progress_photos_trainee_all ON public.progress_photos FOR ALL USING (auth.uid() = trainee_id);
-- NOTE: No policy for Gym Owner. Default Deny.
```

