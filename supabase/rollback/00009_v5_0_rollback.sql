-- =============================================================================
-- Migration: 00009_v5_0_rollback.sql
-- Classification: SAFE ROLLBACK SCRIPT (Database Only)
-- =============================================================================
-- Purpose:
-- Reverts Version 5.0 concurrency additions while strictly preserving:
-- 1. All AS RESTRICTIVE active user safety guards.
-- 2. Non-PII co-participant view boundaries on `conversation_member_profiles`.
-- 3. Storage path constraints and active user protections.
-- 4. PUBLIC and anon revocations.
--
-- Security Profile:
-- Reverts database state to Version 4.9 baseline. Does not re-introduce
-- any known P0 security or privacy vulnerability.
-- =============================================================================

BEGIN;

-- 1. Drop the Version 5.0 transition RPC
DROP FUNCTION IF EXISTS public.begin_account_status_transition(UUID, BOOLEAN);

-- 2. Remove the concurrency columns from profiles
ALTER TABLE public.profiles
  DROP COLUMN IF EXISTS status_operation_token,
  DROP COLUMN IF EXISTS status_version;

COMMIT;

