-- ============================================================================
-- Migration: 00015_v5_6_rollback.sql
-- Description: SECURE Rollback for Version 5.6.
--
-- SECURITY ADVISORY:
-- The pre-00015 implementation of handle_new_user() from 00001_initial_schema.sql
-- contained a critical privilege escalation vulnerability where any client
-- could self-assign the 'owner' role via raw_user_meta_data->>'role'.
--
-- Restoring the exact 00001_initial_schema.sql trigger is STRICTLY PROHIBITED
-- as it would re-open public signup administrative takeover.
--
-- This rollback safely preserves the role escalation guard by forcing all public
-- signups to 'trainee', while reverting 00015-specific logic.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- Safe fallback: all public signups default strictly to 'trainee'.
  -- Privileged roles ('owner', 'trainer') cannot be self-assigned.
  INSERT INTO public.profiles (id, email, full_name, phone, role)
  VALUES (
    NEW.id,
    COALESCE(NEW.email, ''),
    COALESCE(NEW.raw_user_meta_data->>'full_name', ''),
    NEW.raw_user_meta_data->>'phone',
    'trainee'::public.user_role
  );

  INSERT INTO public.trainee_profiles (id)
  VALUES (NEW.id)
  ON CONFLICT (id) DO NOTHING;

  INSERT INTO public.user_preferences (id)
  VALUES (NEW.id)
  ON CONFLICT (id) DO NOTHING;

  RETURN NEW;
END;
$$;

COMMIT;

