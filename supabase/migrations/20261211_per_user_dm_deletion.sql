-- ============================================================================
-- GAMERS ID — PER-USER CONVERSATION & MESSAGE DELETION MIGRATION
-- File: supabase/migrations/20261211_per_user_dm_deletion.sql
--
-- Guarantees that deleting or clearing a conversation or message ONLY hides it
-- for the requesting user (auth.uid()) and NEVER deletes or hides rows for the
-- other participant.
--
-- Safe & idempotent to run in Supabase SQL Editor without breaking existing
-- tables, messages, unread counts, or push notifications.
-- ============================================================================

-- 1. Dedicated per-user conversation visibility / cleared-timestamp table
CREATE TABLE IF NOT EXISTS public.user_conversation_state (
  user_id uuid NOT NULL,
  conversation_key text NOT NULL,
  partner_id text,
  cleared_before timestamptz NOT NULL DEFAULT now(),
  hidden_message_ids text[] NOT NULL DEFAULT '{}'::text[],
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, conversation_key)
);

CREATE INDEX IF NOT EXISTS idx_user_conversation_state_user_updated
  ON public.user_conversation_state (user_id, updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_user_conversation_state_user_partner
  ON public.user_conversation_state (user_id, partner_id)
  WHERE partner_id IS NOT NULL;

ALTER TABLE public.user_conversation_state ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  DROP POLICY IF EXISTS "Users can read own conversation state" ON public.user_conversation_state;
  CREATE POLICY "Users can read own conversation state"
    ON public.user_conversation_state
    FOR SELECT
    USING (auth.uid() = user_id);

  DROP POLICY IF EXISTS "Users can insert own conversation state" ON public.user_conversation_state;
  CREATE POLICY "Users can insert own conversation state"
    ON public.user_conversation_state
    FOR INSERT
    WITH CHECK (auth.uid() = user_id);

  DROP POLICY IF EXISTS "Users can update own conversation state" ON public.user_conversation_state;
  CREATE POLICY "Users can update own conversation state"
    ON public.user_conversation_state
    FOR UPDATE
    USING (auth.uid() = user_id)
    WITH CHECK (auth.uid() = user_id);

  DROP POLICY IF EXISTS "Users can delete own conversation state" ON public.user_conversation_state;
  CREATE POLICY "Users can delete own conversation state"
    ON public.user_conversation_state
    FOR DELETE
    USING (auth.uid() = user_id);
END $$;

GRANT SELECT, INSERT, UPDATE, DELETE ON public.user_conversation_state TO authenticated;

-- Enable realtime on user_conversation_state so per-user clears/hides sync across devices
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    IF NOT EXISTS (
      SELECT 1
      FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime'
        AND schemaname = 'public'
        AND tablename = 'user_conversation_state'
    ) THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.user_conversation_state;
    END IF;
  END IF;
EXCEPTION
  WHEN OTHERS THEN
    NULL;
END $$;

-- 2. Add per-user deleted_for uuid[] column to DM & Group chat tables (when present)
ALTER TABLE IF EXISTS public.direct_messages
  ADD COLUMN IF NOT EXISTS deleted_for uuid[] NOT NULL DEFAULT '{}'::uuid[];

ALTER TABLE IF EXISTS public.chats
  ADD COLUMN IF NOT EXISTS deleted_for uuid[] NOT NULL DEFAULT '{}'::uuid[];

ALTER TABLE IF EXISTS public.messages
  ADD COLUMN IF NOT EXISTS deleted_for uuid[] NOT NULL DEFAULT '{}'::uuid[];

ALTER TABLE IF EXISTS public.match_messages
  ADD COLUMN IF NOT EXISTS deleted_for uuid[] NOT NULL DEFAULT '{}'::uuid[];

ALTER TABLE IF EXISTS public.match_chat
  ADD COLUMN IF NOT EXISTS deleted_for uuid[] NOT NULL DEFAULT '{}'::uuid[];

ALTER TABLE IF EXISTS public.group_messages
  ADD COLUMN IF NOT EXISTS deleted_for uuid[] NOT NULL DEFAULT '{}'::uuid[];

ALTER TABLE IF EXISTS public.groups
  ADD COLUMN IF NOT EXISTS deleted_for uuid[] NOT NULL DEFAULT '{}'::uuid[];

ALTER TABLE IF EXISTS public.group_chats
  ADD COLUMN IF NOT EXISTS deleted_for uuid[] NOT NULL DEFAULT '{}'::uuid[];

DO $$
BEGIN
  IF to_regclass('public.direct_messages') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_direct_messages_deleted_for
      ON public.direct_messages USING GIN (deleted_for);
  END IF;
  IF to_regclass('public.chats') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_chats_deleted_for
      ON public.chats USING GIN (deleted_for);
  END IF;
  IF to_regclass('public.messages') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_messages_deleted_for
      ON public.messages USING GIN (deleted_for);
  END IF;
  IF to_regclass('public.match_messages') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_match_messages_deleted_for
      ON public.match_messages USING GIN (deleted_for);
  END IF;
  IF to_regclass('public.match_chat') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_match_chat_deleted_for
      ON public.match_chat USING GIN (deleted_for);
  END IF;
  IF to_regclass('public.group_messages') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_group_messages_deleted_for
      ON public.group_messages USING GIN (deleted_for);
  END IF;
  IF to_regclass('public.groups') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_groups_deleted_for
      ON public.groups USING GIN (deleted_for);
  END IF;
  IF to_regclass('public.group_chats') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_group_chats_deleted_for
      ON public.group_chats USING GIN (deleted_for);
  END IF;
END $$;

-- 3. Remove any hard-DELETE RLS policies on shared DM & Group chat tables so one participant
--    can never physically delete another participant's conversation, group, or messages.
DO $$
DECLARE
  tbl text;
  pol record;
BEGIN
  FOREACH tbl IN ARRAY ARRAY[
    'direct_messages',
    'chats',
    'messages',
    'match_messages',
    'match_chat',
    'group_messages',
    'groups',
    'group_chats'
  ]
  LOOP
    IF to_regclass('public.' || tbl) IS NOT NULL THEN
      FOR pol IN
        SELECT policyname
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = tbl
          AND cmd = 'DELETE'
      LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', pol.policyname, tbl);
      END LOOP;
    END IF;
  END LOOP;
END $$;

-- 4. General per-user RPC: record a cleared_before cutoff for a conversation key
--    (works for direct messages `dm:<id>`, group chats `group:<id>`, legacy chats, and match chats)
CREATE OR REPLACE FUNCTION public.clear_conversation_for_me(
  p_conversation_key text,
  p_partner_id text DEFAULT NULL,
  p_before timestamptz DEFAULT now()
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_key text := lower(trim(COALESCE(p_conversation_key, '')));
  v_partner text := NULLIF(lower(trim(COALESCE(p_partner_id, ''))), '');
  v_cutoff timestamptz := COALESCE(p_before, now());
BEGIN
  IF v_uid IS NULL OR v_key = '' THEN
    RETURN;
  END IF;

  INSERT INTO public.user_conversation_state (
    user_id,
    conversation_key,
    partner_id,
    cleared_before,
    updated_at
  )
  VALUES (
    v_uid,
    v_key,
    v_partner,
    v_cutoff,
    now()
  )
  ON CONFLICT (user_id, conversation_key)
  DO UPDATE SET
    partner_id = COALESCE(EXCLUDED.partner_id, public.user_conversation_state.partner_id),
    cleared_before = GREATEST(public.user_conversation_state.cleared_before, EXCLUDED.cleared_before),
    updated_at = now();
END;
$$;

-- 5. General per-user RPC: hide a single message ID for auth.uid() ONLY
CREATE OR REPLACE FUNCTION public.hide_message_for_me(
  p_conversation_key text,
  p_message_id text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_key text := lower(trim(COALESCE(p_conversation_key, '')));
  v_msg text := lower(trim(COALESCE(p_message_id, '')));
BEGIN
  IF v_uid IS NULL OR v_key = '' OR v_msg = '' THEN
    RETURN;
  END IF;

  INSERT INTO public.user_conversation_state (
    user_id,
    conversation_key,
    cleared_before,
    hidden_message_ids,
    updated_at
  )
  VALUES (
    v_uid,
    v_key,
    to_timestamp(0),
    ARRAY[v_msg],
    now()
  )
  ON CONFLICT (user_id, conversation_key)
  DO UPDATE SET
    hidden_message_ids = CASE
      WHEN v_msg = ANY(COALESCE(public.user_conversation_state.hidden_message_ids, '{}'::text[]))
        THEN public.user_conversation_state.hidden_message_ids
      ELSE array_append(COALESCE(public.user_conversation_state.hidden_message_ids, '{}'::text[]), v_msg)
    END,
    updated_at = now();
END;
$$;

-- 6. Direct-message RPC: mark a single DM hidden for auth.uid() ONLY
CREATE OR REPLACE FUNCTION public.mark_dm_deleted_for_me(p_message_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_my_ids uuid[] := ARRAY[]::uuid[];
BEGIN
  IF v_uid IS NULL OR p_message_id IS NULL THEN
    RETURN;
  END IF;

  v_my_ids := ARRAY[v_uid];

  IF to_regclass('public.users') IS NOT NULL THEN
    BEGIN
      SELECT COALESCE(array_agg(DISTINCT u_id), ARRAY[]::uuid[]) || v_uid
      INTO v_my_ids
      FROM (
        SELECT u.id AS u_id
        FROM public.users u
        WHERE u.id = v_uid OR COALESCE(to_jsonb(u)->>'uid', '') = v_uid::text
      ) sub
      WHERE u_id IS NOT NULL;
    EXCEPTION
      WHEN OTHERS THEN
        v_my_ids := ARRAY[v_uid];
    END;
  END IF;

  IF to_regclass('public.direct_messages') IS NOT NULL THEN
    UPDATE public.direct_messages dm
    SET deleted_for = CASE
      WHEN v_uid = ANY(COALESCE(dm.deleted_for, '{}'::uuid[])) THEN dm.deleted_for
      ELSE array_append(COALESCE(dm.deleted_for, '{}'::uuid[]), v_uid)
    END
    WHERE dm.id = p_message_id
      AND (
        dm.sender_id = ANY(v_my_ids)
        OR dm.receiver_id = ANY(v_my_ids)
        OR COALESCE(to_jsonb(dm)->>'message', '') LIKE '%[[GM_META:%'
        OR (
          to_regclass('public.users') IS NOT NULL
          AND EXISTS (
            SELECT 1
            FROM public.users gu
            WHERE gu.id = dm.receiver_id
              AND COALESCE(to_jsonb(gu)->>'uid', '') LIKE 'dm_group_%'
          )
        )
      );
  END IF;

  IF to_regclass('public.group_messages') IS NOT NULL THEN
    EXECUTE $sql$
      UPDATE public.group_messages
      SET deleted_for = CASE
        WHEN $1 = ANY(COALESCE(deleted_for, '{}'::uuid[])) THEN deleted_for
        ELSE array_append(COALESCE(deleted_for, '{}'::uuid[]), $1)
      END
      WHERE id = $2
    $sql$
    USING v_uid, p_message_id;
  END IF;
END;
$$;

-- 7. Direct-message RPC: clear/delete a full 1-on-1 DM conversation for auth.uid() ONLY
--    Records cleared_before in user_conversation_state AND marks existing rows in
--    direct_messages.deleted_for for auth.uid() without touching the other participant.
CREATE OR REPLACE FUNCTION public.clear_dm_conversation_for_me(
  p_other_user_id uuid,
  p_before timestamptz DEFAULT now()
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_my_ids uuid[] := ARRAY[]::uuid[];
  v_other_ids uuid[] := ARRAY[]::uuid[];
  v_cutoff timestamptz := COALESCE(p_before, now());
  v_other_id uuid;
BEGIN
  IF v_uid IS NULL OR p_other_user_id IS NULL THEN
    RETURN;
  END IF;

  v_my_ids := ARRAY[v_uid];
  v_other_ids := ARRAY[p_other_user_id];

  IF to_regclass('public.users') IS NOT NULL THEN
    BEGIN
      SELECT COALESCE(array_agg(DISTINCT u_id), ARRAY[]::uuid[]) || v_uid
      INTO v_my_ids
      FROM (
        SELECT u.id AS u_id
        FROM public.users u
        WHERE u.id = v_uid OR COALESCE(to_jsonb(u)->>'uid', '') = v_uid::text
      ) sub
      WHERE u_id IS NOT NULL;

      SELECT COALESCE(array_agg(DISTINCT u_id), ARRAY[]::uuid[]) || p_other_user_id
      INTO v_other_ids
      FROM (
        SELECT u.id AS u_id
        FROM public.users u
        WHERE u.id = p_other_user_id OR COALESCE(to_jsonb(u)->>'uid', '') = p_other_user_id::text
      ) sub
      WHERE u_id IS NOT NULL;
    EXCEPTION
      WHEN OTHERS THEN
        v_my_ids := ARRAY[v_uid];
        v_other_ids := ARRAY[p_other_user_id];
    END;
  END IF;

  -- Persist per-user cleared_before cutoff for every known UUID alias of the partner
  FOREACH v_other_id IN ARRAY v_other_ids
  LOOP
    INSERT INTO public.user_conversation_state (
      user_id,
      conversation_key,
      partner_id,
      cleared_before,
      updated_at
    )
    VALUES (
      v_uid,
      'dm:' || lower(v_other_id::text),
      lower(v_other_id::text),
      v_cutoff,
      now()
    )
    ON CONFLICT (user_id, conversation_key)
    DO UPDATE SET
      cleared_before = GREATEST(public.user_conversation_state.cleared_before, EXCLUDED.cleared_before),
      updated_at = now();
  END LOOP;

  -- Also mark existing direct_messages rows hidden for auth.uid() ONLY
  IF to_regclass('public.direct_messages') IS NOT NULL THEN
    UPDATE public.direct_messages
    SET deleted_for = CASE
      WHEN v_uid = ANY(COALESCE(deleted_for, '{}'::uuid[])) THEN deleted_for
      ELSE array_append(COALESCE(deleted_for, '{}'::uuid[]), v_uid)
    END
    WHERE created_at <= v_cutoff
      AND (
        (sender_id = ANY(v_my_ids) AND receiver_id = ANY(v_other_ids))
        OR (sender_id = ANY(v_other_ids) AND receiver_id = ANY(v_my_ids))
      )
      AND NOT (v_uid = ANY(COALESCE(deleted_for, '{}'::uuid[])));
  END IF;
END;
$$;

-- 8. Group-chat RPC: clear/hide a group chat for auth.uid() ONLY
--    Records cleared_before in user_conversation_state (`group:<id>`) AND marks existing
--    group message rows in direct_messages.deleted_for (and group_messages if present)
--    strictly for auth.uid(). NEVER deletes the group, NEVER kicks auth.uid() out of the
--    group, and NEVER affects other group members.
CREATE OR REPLACE FUNCTION public.clear_group_conversation_for_me(
  p_group_id text,
  p_group_uuid uuid DEFAULT NULL,
  p_before timestamptz DEFAULT now()
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_group_id text := lower(trim(COALESCE(p_group_id, '')));
  v_cutoff timestamptz := COALESCE(p_before, now());
  v_partner text := COALESCE(NULLIF(lower(COALESCE(p_group_uuid::text, '')), ''), v_group_id);
BEGIN
  IF v_uid IS NULL OR v_group_id = '' THEN
    RETURN;
  END IF;

  INSERT INTO public.user_conversation_state (
    user_id,
    conversation_key,
    partner_id,
    cleared_before,
    updated_at
  )
  VALUES (
    v_uid,
    'group:' || v_group_id,
    v_partner,
    v_cutoff,
    now()
  )
  ON CONFLICT (user_id, conversation_key)
  DO UPDATE SET
    partner_id = COALESCE(EXCLUDED.partner_id, public.user_conversation_state.partner_id),
    cleared_before = GREATEST(public.user_conversation_state.cleared_before, EXCLUDED.cleared_before),
    updated_at = now();

  IF to_regclass('public.direct_messages') IS NOT NULL AND p_group_uuid IS NOT NULL THEN
    UPDATE public.direct_messages
    SET deleted_for = CASE
      WHEN v_uid = ANY(COALESCE(deleted_for, '{}'::uuid[])) THEN deleted_for
      ELSE array_append(COALESCE(deleted_for, '{}'::uuid[]), v_uid)
    END
    WHERE created_at <= v_cutoff
      AND (receiver_id = p_group_uuid OR sender_id = p_group_uuid)
      AND NOT (v_uid = ANY(COALESCE(deleted_for, '{}'::uuid[])));
  END IF;

  IF to_regclass('public.group_messages') IS NOT NULL THEN
    BEGIN
      EXECUTE $sql$
        UPDATE public.group_messages
        SET deleted_for = CASE
          WHEN $1 = ANY(COALESCE(deleted_for, '{}'::uuid[])) THEN deleted_for
          ELSE array_append(COALESCE(deleted_for, '{}'::uuid[]), $1)
        END
        WHERE created_at <= $2
          AND lower(group_id::text) = $3
          AND NOT ($1 = ANY(COALESCE(deleted_for, '{}'::uuid[])))
      $sql$
      USING v_uid, v_cutoff, v_group_id;
    EXCEPTION
      WHEN OTHERS THEN
        NULL;
    END;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.clear_conversation_for_me(text, text, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.clear_conversation_for_me(text, text, timestamptz) TO authenticated;

REVOKE ALL ON FUNCTION public.hide_message_for_me(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.hide_message_for_me(text, text) TO authenticated;

REVOKE ALL ON FUNCTION public.mark_dm_deleted_for_me(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.mark_dm_deleted_for_me(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.clear_dm_conversation_for_me(uuid, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.clear_dm_conversation_for_me(uuid, timestamptz) TO authenticated;

REVOKE ALL ON FUNCTION public.clear_group_conversation_for_me(text, uuid, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.clear_group_conversation_for_me(text, uuid, timestamptz) TO authenticated;

-- 9. DM & Group Chat Emoji Reaction RPC:
--    Allows any authenticated participant/member to add, switch, or remove an emoji reaction
--    on a DM or Group message without being blocked by sender-only UPDATE RLS policies,
--    and keeps all fan-out group rows sharing the same grp_msg_id synchronized.
CREATE OR REPLACE FUNCTION public.toggle_chat_message_reaction(
  p_message_id uuid,
  p_reactions jsonb,
  p_encoded_message text DEFAULT NULL,
  p_group_msg_id text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_my_ids uuid[] := ARRAY[]::uuid[];
  v_clean_group_msg_id text := trim(COALESCE(p_group_msg_id, ''));
  v_has_reactions_col boolean := false;
  v_updated_count int := 0;
  v_row_count int := 0;
BEGIN
  IF v_uid IS NULL OR (p_message_id IS NULL AND v_clean_group_msg_id = '') THEN
    RETURN false;
  END IF;

  v_my_ids := ARRAY[v_uid];

  IF to_regclass('public.users') IS NOT NULL THEN
    BEGIN
      SELECT COALESCE(array_agg(DISTINCT u_id), ARRAY[]::uuid[]) || v_uid
      INTO v_my_ids
      FROM (
        SELECT u.id AS u_id
        FROM public.users u
        WHERE u.id = v_uid OR COALESCE(to_jsonb(u)->>'uid', '') = v_uid::text
      ) sub
      WHERE u_id IS NOT NULL;
    EXCEPTION
      WHEN OTHERS THEN
        v_my_ids := ARRAY[v_uid];
    END;
  END IF;

  IF to_regclass('public.direct_messages') IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1
      FROM information_schema.columns
      WHERE table_schema = 'public'
        AND table_name = 'direct_messages'
        AND column_name = 'reactions'
    ) INTO v_has_reactions_col;

    IF v_has_reactions_col THEN
      EXECUTE $sql$
        UPDATE public.direct_messages dm
        SET
          reactions = COALESCE($1, '{}'::jsonb),
          message = CASE
            WHEN $2 IS NOT NULL AND length($2) > 0 THEN $2
            ELSE dm.message
          END
        WHERE (
          ($3 IS NOT NULL AND dm.id = $3)
          OR (
            $4 <> ''
            AND dm.message LIKE ('%"grp_msg_id":"' || $4 || '"%')
          )
        )
        AND (
          dm.sender_id = ANY($5)
          OR dm.receiver_id = ANY($5)
          OR COALESCE(dm.message, '') LIKE '%[[GM_META:%'
          OR (
            to_regclass('public.users') IS NOT NULL
            AND EXISTS (
              SELECT 1
              FROM public.users gu
              WHERE gu.id = dm.receiver_id
                AND COALESCE(to_jsonb(gu)->>'uid', '') LIKE 'dm_group_%'
            )
          )
        )
      $sql$
      USING p_reactions, p_encoded_message, p_message_id, v_clean_group_msg_id, v_my_ids;
      GET DIAGNOSTICS v_row_count = ROW_COUNT;
      v_updated_count := v_updated_count + v_row_count;
    ELSE
      UPDATE public.direct_messages dm
      SET message = CASE
        WHEN p_encoded_message IS NOT NULL AND length(p_encoded_message) > 0
          THEN p_encoded_message
        ELSE dm.message
      END
      WHERE (
        (p_message_id IS NOT NULL AND dm.id = p_message_id)
        OR (
          v_clean_group_msg_id <> ''
          AND dm.message LIKE ('%"grp_msg_id":"' || v_clean_group_msg_id || '"%')
        )
      )
      AND (
        dm.sender_id = ANY(v_my_ids)
        OR dm.receiver_id = ANY(v_my_ids)
        OR COALESCE(dm.message, '') LIKE '%[[GM_META:%'
        OR (
          to_regclass('public.users') IS NOT NULL
          AND EXISTS (
            SELECT 1
            FROM public.users gu
            WHERE gu.id = dm.receiver_id
              AND COALESCE(to_jsonb(gu)->>'uid', '') LIKE 'dm_group_%'
          )
        )
      );
      GET DIAGNOSTICS v_row_count = ROW_COUNT;
      v_updated_count := v_updated_count + v_row_count;
    END IF;
  END IF;

  IF to_regclass('public.messages') IS NOT NULL THEN
    BEGIN
      SELECT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'messages'
          AND column_name = 'reactions'
      ) INTO v_has_reactions_col;

      IF v_has_reactions_col THEN
        EXECUTE $sql$
          UPDATE public.messages m
          SET
            reactions = COALESCE($1, '{}'::jsonb),
            message = CASE
              WHEN $2 IS NOT NULL AND length($2) > 0 THEN $2
              ELSE m.message
            END
          WHERE ($3 IS NOT NULL AND m.id = $3)
             OR ($4 <> '' AND m.message LIKE ('%"grp_msg_id":"' || $4 || '"%'))
        $sql$
        USING p_reactions, p_encoded_message, p_message_id, v_clean_group_msg_id;
      ELSE
        EXECUTE $sql$
          UPDATE public.messages m
          SET message = CASE
            WHEN $1 IS NOT NULL AND length($1) > 0 THEN $1
            ELSE m.message
          END
          WHERE ($2 IS NOT NULL AND m.id = $2)
             OR ($3 <> '' AND m.message LIKE ('%"grp_msg_id":"' || $3 || '"%'))
        $sql$
        USING p_encoded_message, p_message_id, v_clean_group_msg_id;
      END IF;
      GET DIAGNOSTICS v_row_count = ROW_COUNT;
      v_updated_count := v_updated_count + v_row_count;
    EXCEPTION
      WHEN OTHERS THEN
        NULL;
    END;
  END IF;

  RETURN v_updated_count > 0;
END;
$$;

REVOKE ALL ON FUNCTION public.toggle_chat_message_reaction(uuid, jsonb, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.toggle_chat_message_reaction(uuid, jsonb, text, text) TO authenticated;

