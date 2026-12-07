-- =============================================================================
-- Migration / Script: 00013_verify_catalog_security.sql
-- Classification: READ-ONLY CATALOG AUDIT AND VERIFICATION QUERIES
-- =============================================================================
-- Purpose:
-- Executes rigorous system catalog introspection against PostgreSQL metadata
-- to verify RLS policies, role grants, table ownership, RPC execution permissions,
-- and non-cascading foreign key constraints.
-- =============================================================================

-- 1. Verify Audit Log Table Grants (No INSERT/UPDATE/DELETE for authenticated/anon)
SELECT
  grantee,
  table_schema,
  table_name,
  privilege_type
FROM information_schema.role_table_grants
WHERE table_schema = 'public'
  AND table_name = 'account_status_audit_log'
ORDER BY grantee, privilege_type;

-- 2. Verify RPC Execution Privileges (reconcile_account_status granted ONLY to service_role)
SELECT
  routine_schema,
  routine_name,
  grantee,
  privilege_type
FROM information_schema.routine_privileges
WHERE routine_schema = 'public'
  AND routine_name IN (
    'reconcile_account_status',
    'begin_account_status_transition',
    'commit_account_status_transition',
    'abort_account_status_transition'
  )
ORDER BY routine_name, grantee;

-- 3. Verify Foreign Key Configuration on account_status_audit_log (confdeltype = 'n' for SET NULL)
SELECT
  conname AS constraint_name,
  conrelid::regclass AS table_name,
  confrelid::regclass AS foreign_table,
  CASE confdeltype
    WHEN 'a' THEN 'NO ACTION'
    WHEN 'r' THEN 'RESTRICT'
    WHEN 'c' THEN 'CASCADE'
    WHEN 'n' THEN 'SET NULL'
    WHEN 'd' THEN 'SET DEFAULT'
  END AS on_delete_action
FROM pg_constraint
WHERE conrelid = 'public.account_status_audit_log'::regclass
  AND contype = 'f';

-- 4. Verify Active User Restrictive RLS Guards across all 14 domain tables
SELECT
  schemaname,
  tablename,
  policyname,
  permissive,
  roles,
  cmd,
  qual
FROM pg_policies
WHERE schemaname = 'public'
  AND (
    policyname ILIKE '%active_user_guard%'
    OR tablename IN (
      'profiles', 'trainer_profiles', 'trainee_profiles',
      'trainer_trainee_assignments', 'exercises', 'workout_plans',
      'trainee_workout_assignments', 'trainee_workout_logs',
      'conversations', 'conversation_members', 'chat_messages',
      'daily_nutrition_logs', 'daily_macro_targets', 'push_subscriptions',
      'account_status_audit_log'
    )
  )
ORDER BY tablename, policyname;

