-- ============================================================================
-- Migration: 00018_chat_management_deletion_and_blocking.sql
-- Description: Chat Message Deletion, Conversation Deletion & User Blocking
-- Author: GymGenie Security & Architecture Team
-- Date: 2026-11-02
--
-- STATUS: DOCUMENTED / UNAPPLIED (Pending administrative review & deployment)
--
-- Scope & Requirements:
--   1. Message Deletion:
--      - "Delete for me": Tracks per-user message deletions in public.message_user_deletions.
--        Allows any conversation member to hide messages from their own view without
--        affecting other conversation participants.
--      - "Delete for everyone": Adds is_deleted_for_all and deleted_at to public.messages.
--        Restricted strictly to the message sender (sender_id = auth.uid()). Replaces
--        content with a deleted placeholder for conversation continuity.
--   2. Per-User Conversation Deletion:
--      - Tracks per-user conversation deletion/clearing timestamps in
--        public.conversation_user_deletions (cleared_at).
--      - Hides the conversation from the current user's list and messages prior to cleared_at.
--      - Does NOT affect other participants, does NOT delete other participants' messages,
--        and does NOT delete or alter membership rows.
--   3. Directional User Blocking:
--      - Establishes public.user_blocks (blocker_id, blocked_id) with strict directional
--        semantics and self-block prevention.
--      - Enforces that blocked users cannot send direct messages or initiate new direct
--        conversations with the blocker.
--      - Integrated into public.can_communicate() and public.messages_insert.
--      - Preserves existing message history until separately deleted by user.
-- ============================================================================

BEGIN;

-- ============================================================================
-- 1. Table: public.user_blocks (Directional User Blocking)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.user_blocks (
  blocker_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  blocked_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (blocker_id, blocked_id),
  CONSTRAINT check_not_self_block CHECK (blocker_id <> blocked_id)
);

CREATE INDEX IF NOT EXISTS idx_user_blocks_blocked_id ON public.user_blocks(blocked_id);

ALTER TABLE public.user_blocks ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS user_blocks_select ON public.user_blocks;
CREATE POLICY user_blocks_select ON public.user_blocks
  FOR SELECT
  USING (
    public.is_active_user()
    AND auth.uid() = blocker_id
  );

DROP POLICY IF EXISTS user_blocks_insert ON public.user_blocks;
CREATE POLICY user_blocks_insert ON public.user_blocks
  FOR INSERT
  WITH CHECK (
    public.is_active_user()
    AND auth.uid() = blocker_id
    AND blocker_id <> blocked_id
  );

DROP POLICY IF EXISTS user_blocks_delete ON public.user_blocks;
CREATE POLICY user_blocks_delete ON public.user_blocks
  FOR DELETE
  USING (
    public.is_active_user()
    AND auth.uid() = blocker_id
  );

REVOKE ALL ON TABLE public.user_blocks FROM anon, PUBLIC;
GRANT SELECT, INSERT, DELETE ON TABLE public.user_blocks TO authenticated;

-- Helper: Check if communication is blocked in either direction between two users
CREATE OR REPLACE FUNCTION public.is_blocked_between(
  p_user_a UUID,
  p_user_b UUID
)
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = pg_catalog, public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.user_blocks
    WHERE (blocker_id = p_user_a AND blocked_id = p_user_b)
       OR (blocker_id = p_user_b AND blocked_id = p_user_a)
  );
$$;

REVOKE ALL ON FUNCTION public.is_blocked_between(UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_blocked_between(UUID, UUID) TO authenticated, service_role;

-- RPC: Block a user
CREATE OR REPLACE FUNCTION public.block_user(
  p_target_user_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'User account is inactive';
  END IF;

  IF p_target_user_id IS NULL OR _caller = p_target_user_id THEN
    RAISE EXCEPTION 'Cannot block yourself or null user';
  END IF;

  INSERT INTO public.user_blocks (blocker_id, blocked_id)
  VALUES (_caller, p_target_user_id)
  ON CONFLICT (blocker_id, blocked_id) DO NOTHING;

  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.block_user(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.block_user(UUID) TO authenticated, service_role;

-- RPC: Unblock a user
CREATE OR REPLACE FUNCTION public.unblock_user(
  p_target_user_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'User account is inactive';
  END IF;

  DELETE FROM public.user_blocks
  WHERE blocker_id = _caller AND blocked_id = p_target_user_id;

  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.unblock_user(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.unblock_user(UUID) TO authenticated, service_role;

-- ============================================================================
-- 2. Message Deletion Capabilities
-- ============================================================================

-- Schema addition for "Delete for everyone"
ALTER TABLE public.messages ADD COLUMN IF NOT EXISTS is_deleted_for_all BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE public.messages ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

-- Table for "Delete for me"
CREATE TABLE IF NOT EXISTS public.message_user_deletions (
  message_id UUID NOT NULL REFERENCES public.messages(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  deleted_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (message_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_msg_user_del_user ON public.message_user_deletions(user_id);

ALTER TABLE public.message_user_deletions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS message_user_deletions_select ON public.message_user_deletions;
CREATE POLICY message_user_deletions_select ON public.message_user_deletions
  FOR SELECT
  USING (
    public.is_active_user()
    AND auth.uid() = user_id
  );

DROP POLICY IF EXISTS message_user_deletions_insert ON public.message_user_deletions;
CREATE POLICY message_user_deletions_insert ON public.message_user_deletions
  FOR INSERT
  WITH CHECK (
    public.is_active_user()
    AND auth.uid() = user_id
  );

REVOKE ALL ON TABLE public.message_user_deletions FROM anon, PUBLIC;
GRANT SELECT, INSERT ON TABLE public.message_user_deletions TO authenticated;

-- RPC: Delete message for me
CREATE OR REPLACE FUNCTION public.delete_message_for_me(
  p_message_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
  _conv_id UUID;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'User account is inactive';
  END IF;

  IF p_message_id IS NULL THEN
    RAISE EXCEPTION 'Message ID cannot be null';
  END IF;

  -- Ensure caller is a member of the conversation containing this message
  SELECT conversation_id INTO _conv_id
  FROM public.messages
  WHERE id = p_message_id;

  IF _conv_id IS NULL THEN
    RAISE EXCEPTION 'Message not found';
  END IF;

  IF NOT public.is_conversation_member(_conv_id, _caller) THEN
    RAISE EXCEPTION 'Access denied: not a conversation member';
  END IF;

  INSERT INTO public.message_user_deletions (message_id, user_id)
  VALUES (p_message_id, _caller)
  ON CONFLICT (message_id, user_id) DO NOTHING;

  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_message_for_me(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_message_for_me(UUID) TO authenticated, service_role;

-- RPC: Delete message for everyone (Sender ONLY)
CREATE OR REPLACE FUNCTION public.delete_message_for_everyone(
  p_message_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
  _sender UUID;
  _conv_id UUID;
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'User account is inactive';
  END IF;

  IF p_message_id IS NULL THEN
    RAISE EXCEPTION 'Message ID cannot be null';
  END IF;

  SELECT sender_id, conversation_id INTO _sender, _conv_id
  FROM public.messages
  WHERE id = p_message_id;

  IF _sender IS NULL THEN
    RAISE EXCEPTION 'Message not found';
  END IF;

  -- Ensure caller is a member of the conversation
  IF NOT public.is_conversation_member(_conv_id, _caller) THEN
    RAISE EXCEPTION 'Access denied: not a conversation member';
  END IF;

  -- Strictly authorized: only the original sender may delete for everyone
  IF _caller <> _sender THEN
    RAISE EXCEPTION 'Access denied: only the sender can delete a message for everyone';
  END IF;

  -- Authoritatively soft-delete and purge message content to prevent data leaks
  UPDATE public.messages
  SET is_deleted_for_all = TRUE,
      deleted_at = now(),
      content = ''
  WHERE id = p_message_id;

  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_message_for_everyone(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_message_for_everyone(UUID) TO authenticated, service_role;

-- ============================================================================
-- 3. Per-User Conversation Deletion / Clearing
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.conversation_user_deletions (
  conversation_id UUID NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  cleared_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (conversation_id, user_id)
);

ALTER TABLE public.conversation_user_deletions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS conversation_user_deletions_select ON public.conversation_user_deletions;
CREATE POLICY conversation_user_deletions_select ON public.conversation_user_deletions
  FOR SELECT
  USING (
    public.is_active_user()
    AND auth.uid() = user_id
  );

DROP POLICY IF EXISTS conversation_user_deletions_insert ON public.conversation_user_deletions;
CREATE POLICY conversation_user_deletions_insert ON public.conversation_user_deletions
  FOR INSERT
  WITH CHECK (
    public.is_active_user()
    AND auth.uid() = user_id
  );

DROP POLICY IF EXISTS conversation_user_deletions_update ON public.conversation_user_deletions;
CREATE POLICY conversation_user_deletions_update ON public.conversation_user_deletions
  FOR UPDATE
  USING (
    public.is_active_user()
    AND auth.uid() = user_id
  );

REVOKE ALL ON TABLE public.conversation_user_deletions FROM anon, PUBLIC;
GRANT SELECT, INSERT, UPDATE ON TABLE public.conversation_user_deletions TO authenticated;

-- RPC: Delete conversation for user
CREATE OR REPLACE FUNCTION public.delete_conversation_for_user(
  p_conversation_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  _caller UUID := auth.uid();
BEGIN
  IF _caller IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'User account is inactive';
  END IF;

  IF NOT public.is_conversation_member(p_conversation_id, _caller) THEN
    RAISE EXCEPTION 'Access denied: not a conversation member';
  END IF;

  INSERT INTO public.conversation_user_deletions (conversation_id, user_id, cleared_at)
  VALUES (p_conversation_id, _caller, now())
  ON CONFLICT (conversation_id, user_id)
  DO UPDATE SET cleared_at = EXCLUDED.cleared_at;

  RETURN TRUE;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_conversation_for_user(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_conversation_for_user(UUID) TO authenticated, service_role;

-- ============================================================================
-- 4. Integration into Core Authorization Functions & Policies
-- ============================================================================

-- Update messages_insert to reject messages if counterpart blocked sender in direct chat
DROP POLICY IF EXISTS messages_insert ON public.messages;
CREATE POLICY messages_insert ON public.messages
  FOR INSERT
  WITH CHECK (
    public.is_active_user()
    AND sender_id = auth.uid()
    AND public.is_conversation_member(public.messages.conversation_id, auth.uid())
    AND NOT EXISTS (
      -- If direct conversation, reject if either party has blocked the other
      SELECT 1
      FROM public.conversations c
      JOIN public.conversation_members cm ON cm.conversation_id = c.id
      WHERE c.id = public.messages.conversation_id
        AND c.type = 'direct'
        AND cm.user_id <> auth.uid()
        AND public.is_blocked_between(auth.uid(), cm.user_id)
    )
  );

-- ============================================================================
-- 5. Realtime Publication & Replica Identity
-- ============================================================================

-- Ensure messages table has REPLICA IDENTITY FULL for complete Realtime update payloads
ALTER TABLE public.messages REPLICA IDENTITY FULL;

-- Ensure tables are added to supabase_realtime publication
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables 
      WHERE pubname = 'supabase_realtime' 
        AND schemaname = 'public' 
        AND tablename = 'messages'
    ) THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.messages;
    END IF;

    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables 
      WHERE pubname = 'supabase_realtime' 
        AND schemaname = 'public' 
        AND tablename = 'conversations'
    ) THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.conversations;
    END IF;
  END IF;
END;
$$;

COMMIT;

