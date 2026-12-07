-- Migration: 00010_v5_1_durable_transitions_and_rls.sql
-- Description: GymGenie Version 5.1 Two-Phase Durable Transitions & Complete Restrictive RLS Guards
-- Strictly forward-only; does not modify historical migrations.

BEGIN;

-- ============================================================================
-- 1. Profiles Concurrency & Durable Operation Columns
-- Tracks explicit state machine: pending -> auth_applied -> completed | failed | reconciliation_required
-- ============================================================================

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS status_version INT NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS status_operation_token UUID,
  ADD COLUMN IF NOT EXISTS status_operation_state TEXT NOT NULL DEFAULT 'completed',
  ADD COLUMN IF NOT EXISTS status_requested_active BOOLEAN,
  ADD COLUMN IF NOT EXISTS status_operation_expires_at TIMESTAMPTZ;

-- Ensure status_operation_state constraint exists
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'chk_profiles_status_operation_state'
  ) THEN
    ALTER TABLE public.profiles
      ADD CONSTRAINT chk_profiles_status_operation_state
      CHECK (status_operation_state IN ('pending', 'auth_applied', 'completed', 'failed', 'reconciliation_required'));
  END IF;
END $$;

-- ============================================================================
-- 2. Two-Phase Transition RPCs
-- ============================================================================

-- Step 1: Operation Reservation RPC (Phase 1)
-- Reserves the transition lease, increments version, and generates operation token.
-- DOES NOT modify profiles.is_active!
CREATE OR REPLACE FUNCTION public.begin_account_status_transition(
  p_profile_id UUID,
  p_requested_active BOOLEAN,
  p_lease_seconds INT DEFAULT 20
)
RETURNS TABLE (
  operation_token UUID,
  status_version INT,
  original_is_active BOOLEAN,
  lease_expires_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _target_role public.user_role;
  _current_is_active BOOLEAN;
  _current_version INT;
  _current_state TEXT;
  _current_expires TIMESTAMPTZ;
  _new_token UUID := gen_random_uuid();
  _new_version INT;
  _lease_expires TIMESTAMPTZ;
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
  IF p_profile_id = _caller AND p_requested_active = false THEN
    RAISE EXCEPTION 'Gym owner cannot deactivate their own account' USING ERRCODE = '42501';
  END IF;

  -- Validate target profile
  SELECT role, is_active, status_version, status_operation_state, status_operation_expires_at
  INTO _target_role, _current_is_active, _current_version, _current_state, _current_expires
  FROM public.profiles
  WHERE id = p_profile_id;

  IF _target_role IS NULL THEN
    RAISE EXCEPTION 'Target profile does not exist' USING ERRCODE = '22000';
  END IF;

  IF _target_role = 'owner' AND p_profile_id <> _caller THEN
    RAISE EXCEPTION 'Modifying the account status of another gym owner is not permitted' USING ERRCODE = '42501';
  END IF;

  -- Concurrency check: Reject if an unexpired operation is currently pending
  IF _current_state IN ('pending', 'auth_applied') AND _current_expires > now() THEN
    RAISE EXCEPTION 'Concurrent account transition already in progress for this profile' USING ERRCODE = '55P03';
  END IF;

  -- Calculate new monotonic version and lease window
  _new_version := coalesce(_current_version, 1) + 1;
  _lease_expires := now() + (least(greatest(p_lease_seconds, 5), 60) || ' seconds')::interval;

  -- Reserve the transition: DO NOT touch is_active yet!
  UPDATE public.profiles
  SET
    status_version = _new_version,
    status_operation_token = _new_token,
    status_operation_state = 'pending',
    status_requested_active = p_requested_active,
    status_operation_expires_at = _lease_expires,
    updated_at = now()
  WHERE id = p_profile_id;

  RETURN QUERY SELECT _new_token, _new_version, _current_is_active, _lease_expires;
END;
$$;

ALTER FUNCTION public.begin_account_status_transition(UUID, BOOLEAN, INT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN, INT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN, INT) FROM anon;
GRANT EXECUTE ON FUNCTION public.begin_account_status_transition(UUID, BOOLEAN, INT) TO authenticated;

-- Step 2: Operation Commit RPC (Phase 2)
-- Commits the requested active status ONLY if the operation token and version still match.
CREATE OR REPLACE FUNCTION public.commit_account_status_transition(
  p_profile_id UUID,
  p_operation_token UUID,
  p_expected_version INT
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _current_token UUID;
  _current_version INT;
  _requested_active BOOLEAN;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can commit account status' USING ERRCODE = '42501';
  END IF;

  SELECT status_operation_token, status_version, status_requested_active
  INTO _current_token, _current_version, _requested_active
  FROM public.profiles
  WHERE id = p_profile_id;

  -- Check token and version fencing
  IF _current_token <> p_operation_token OR _current_version <> p_expected_version THEN
    RAISE EXCEPTION 'Stale transition commit rejected: operation was superseded' USING ERRCODE = '55000';
  END IF;

  -- Atomically apply requested status and mark completed
  UPDATE public.profiles
  SET
    is_active = _requested_active,
    status_operation_state = 'completed',
    status_operation_expires_at = NULL,
    updated_at = now()
  WHERE id = p_profile_id;
END;
$$;

ALTER FUNCTION public.commit_account_status_transition(UUID, UUID, INT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) FROM anon;
GRANT EXECUTE ON FUNCTION public.commit_account_status_transition(UUID, UUID, INT) TO authenticated;

-- Step 3: Operation Abort / Reconciliation RPC
-- Marks the operation failed or reconciliation_required without modifying is_active.
CREATE OR REPLACE FUNCTION public.abort_account_status_transition(
  p_profile_id UUID,
  p_operation_token UUID,
  p_final_state TEXT DEFAULT 'failed'
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  _caller UUID := auth.uid();
  _current_token UUID;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated' USING ERRCODE = '28000';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('account_status_' || p_profile_id::text)::bigint);

  IF NOT (public.is_active_user() AND public.is_owner(_caller)) THEN
    RAISE EXCEPTION 'Only an active gym owner can abort account status' USING ERRCODE = '42501';
  END IF;

  IF p_final_state NOT IN ('failed', 'reconciliation_required') THEN
    RAISE EXCEPTION 'Invalid final abort state' USING ERRCODE = '22000';
  END IF;

  SELECT status_operation_token INTO _current_token
  FROM public.profiles
  WHERE id = p_profile_id;

  -- Only abort if token matches (do not overwrite newer operation)
  IF _current_token = p_operation_token THEN
    UPDATE public.profiles
    SET
      status_operation_state = p_final_state,
      status_operation_expires_at = NULL,
      updated_at = now()
    WHERE id = p_profile_id;
  END IF;
END;
$$;

ALTER FUNCTION public.abort_account_status_transition(UUID, UUID, TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.abort_account_status_transition(UUID, UUID, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.abort_account_status_transition(UUID, UUID, TEXT) FROM anon;
GRANT EXECUTE ON FUNCTION public.abort_account_status_transition(UUID, UUID, TEXT) TO authenticated;

-- ============================================================================
-- 3. Complete Active-User Restrictive Guards: trainer_profiles & trainee_profiles
-- Closes the gap where inactive users could read/update trainer/trainee metadata.
-- ============================================================================

DROP POLICY IF EXISTS "trainer_profiles_active_user_guard" ON public.trainer_profiles;
CREATE POLICY "trainer_profiles_active_user_guard" ON public.trainer_profiles
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

DROP POLICY IF EXISTS "trainee_profiles_active_user_guard" ON public.trainee_profiles;
CREATE POLICY "trainee_profiles_active_user_guard" ON public.trainee_profiles
  AS RESTRICTIVE
  FOR ALL
  TO authenticated
  USING (public.is_active_user())
  WITH CHECK (public.is_active_user());

COMMIT;

