-- Verification Script: 00014_verify_privilege_boundaries.sql
-- Description: Staging catalog introspection queries to verify privilege boundaries,
-- security definer settings, table privileges, and audit columns for Version 5.5.
-- Read-only verification; safe for staging and local query inspection.

-- 1. Verify Routine Execution Privileges (Expectations: service_role only for reconcile, authenticated + service_role for abort)
SELECT
  routine_schema,
  routine_name,
  grantee,
  privilege_type
FROM information_schema.routine_privileges
WHERE routine_schema = 'public'
  AND routine_name IN (
    'reconcile_account_status',
    'abort_account_status_transition',
    'begin_account_status_transition',
    'commit_account_status_transition'
  )
ORDER BY routine_name, grantee;

-- 2. Verify Security Definer Flag on All Account Status RPCs (Expectation: prosecdef = true)
SELECT
  p.proname AS function_name,
  pg_get_function_identity_arguments(p.oid) AS arguments,
  p.prosecdef AS is_security_definer,
  r.rolname AS owner
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
JOIN pg_roles r ON r.oid = p.proowner
WHERE n.nspname = 'public'
  AND p.proname IN (
    'reconcile_account_status',
    'abort_account_status_transition',
    'begin_account_status_transition',
    'commit_account_status_transition'
  );

-- 3. Verify Table Privileges on account_status_audit_log (Expectation: SELECT only for authenticated; NO INSERT/UPDATE/DELETE)
SELECT
  table_schema,
  table_name,
  grantee,
  privilege_type
FROM information_schema.table_privileges
WHERE table_schema = 'public'
  AND table_name = 'account_status_audit_log'
ORDER BY grantee, privilege_type;

-- 4. Verify account_status_audit_log Columns Added in Version 5.5
SELECT
  table_name,
  column_name,
  data_type,
  is_nullable,
  column_default
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name = 'account_status_audit_log'
  AND column_name IN (
    'auth_login_allowed',
    'observed_ban_type',
    'escalation_verified',
    'administrative_ban_preserved'
  )
ORDER BY column_name;

-- 5. Strict Assertion Check: Query returns 0 rows if permissions are compliant
-- Returns offending rows if any client role has illicit privileges on reconcile_account_status or audit_log
SELECT
  'VIOLATION: Direct client privilege on reconcile_account_status' AS check_name,
  grantee,
  privilege_type
FROM information_schema.routine_privileges
WHERE routine_schema = 'public'
  AND routine_name = 'reconcile_account_status'
  AND grantee IN ('PUBLIC', 'anon', 'authenticated')

UNION ALL

SELECT
  'VIOLATION: Client write privilege on account_status_audit_log' AS check_name,
  grantee,
  privilege_type
FROM information_schema.table_privileges
WHERE table_schema = 'public'
  AND table_name = 'account_status_audit_log'
  AND grantee IN ('PUBLIC', 'anon')

UNION ALL

SELECT
  'VIOLATION: Authenticated mutation privilege on account_status_audit_log' AS check_name,
  grantee,
  privilege_type
FROM information_schema.table_privileges
WHERE table_schema = 'public'
  AND table_name = 'account_status_audit_log'
  AND grantee = 'authenticated'
  AND privilege_type IN ('INSERT', 'UPDATE', 'DELETE');
