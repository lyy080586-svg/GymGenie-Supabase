-- Migration: 00009_v5_0_concurrency_and_storage_hardening.sql
-- Description: GymGenie Version 5.0 Concurrency Control & State Reconciliation
-- Strictly forward-only; does not modify historical migrations.

BEGIN;

-- ============================================================================
-- 1. Profiles Concurrency State Columns
-- Adds durable monotonic versioning and unique transition operation tokens.
-- ============================================================================

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS status_version INT NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS status_operation_token UUID;

-- ============================================================================
-- 2. Concurrency-Safe Account Status Transition RPC
-- Serializes status transitions per-user with transaction-level advisory locks.
-- Advances status_version monotonically and generates a unique operation_token.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.begin_account_status_transition(
  p_profile_id UUID,
  p_enable BOOLEAN
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _target_role public.user_role;
  _new_token UUID := gen_random_uuid();
  _new_version INT;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  -- Transaction-level advisory lock serializes transitions for this exact user
  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  -- Validate caller authorization
  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can modify account status' USING ERRCODE = '42501';
  END IF;

  -- Guard against owner self-deactivation
  IF p_profile_id = _caller AND p_enable = false THEN
    RAISE EXCEPTION 'Gym owner cannot deactivate their own account' USING ERRCODE = '42501';
  END IF;

  -- Validate target profile existence and role
  SELECT role, status_version INTO _target_role, _new_version
  FROM public.profiles
  WHERE id = p_profile_id;

  IF _target_role IS NULL THEN
    RAISE EXCEPTION 'Target profile does not exist' USING ERRCODE = '22000';
  END IF;

  IF _target_role = 'owner' AND p_profile_id <> _caller THEN
    RAISE EXCEPTION 'Modifying the account status of another gym owner is not permitted' USING ERRCODE = '42501';
  END IF;

  -- Increment monotonic version
  _new_version := coalesce(_new_version, 1) + 1;

  UPDATE public.profiles
  SET
    is_active = p_enable,
    status_version = _new_version,
    status_operation_token = _new_token,
    updated_at = now()
  WHERE id = p_profile_id;

  RETURN _new_token;
END;
$$;

ALTER FUNCTION public.begin_account_status_transition(UUID, BOOLEAN) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN) FROM anon;
GRANT EXECUTE ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN) TO authenticated;

COMMIT;

