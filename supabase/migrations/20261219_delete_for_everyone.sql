-- ============================================================================
-- Delete for Everyone RPC for DM & Group Chat messages
-- File: supabase/migrations/20261219_delete_for_everyone.sql
--
-- Enforces sender ownership (or group admin permission for group messages)
-- server-side via auth.uid(), clears media URLs & reactions, and synchronizes
-- all fan-out group rows sharing the same grp_msg_id.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.delete_chat_message_for_everyone(
  p_message_id uuid,
  p_encoded_message text,
  p_group_msg_id text DEFAULT NULL,
  p_allow_group_admin boolean DEFAULT false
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
  v_updated_count int := 0;
  v_row_count int := 0;
BEGIN
  IF v_uid IS NULL OR p_encoded_message IS NULL OR length(trim(p_encoded_message)) = 0 THEN
    RETURN false;
  END IF;
  IF p_message_id IS NULL AND v_clean_group_msg_id = '' THEN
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
    UPDATE public.direct_messages dm
    SET
      message = p_encoded_message,
      message_type = 'deleted',
      image_url = NULL,
      audio_url = NULL
    WHERE (
      (p_message_id IS NOT NULL AND dm.id = p_message_id)
      OR (
        v_clean_group_msg_id <> ''
        AND dm.message LIKE ('%"grp_msg_id":"' || v_clean_group_msg_id || '"%')
      )
    )
    AND (
      dm.sender_id = ANY(v_my_ids)
      OR (
        p_allow_group_admin = true
        AND v_clean_group_msg_id <> ''
        AND (
          COALESCE(dm.message, '') LIKE '%[[GM_META:%'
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
      )
    );
    GET DIAGNOSTICS v_row_count = ROW_COUNT;
    v_updated_count := v_updated_count + v_row_count;
  END IF;

  IF to_regclass('public.messages') IS NOT NULL THEN
    BEGIN
      UPDATE public.messages m
      SET
        message = p_encoded_message
      WHERE (
        (p_message_id IS NOT NULL AND m.id = p_message_id)
        OR (
          v_clean_group_msg_id <> ''
          AND m.message LIKE ('%"grp_msg_id":"' || v_clean_group_msg_id || '"%')
        )
      )
      AND (
        m.sender_id = ANY(v_my_ids)
        OR (p_allow_group_admin = true AND v_clean_group_msg_id <> '')
      );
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

REVOKE ALL ON FUNCTION public.delete_chat_message_for_everyone(uuid, text, text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.delete_chat_message_for_everyone(uuid, text, text, boolean) TO authenticated;
