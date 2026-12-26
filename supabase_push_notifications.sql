-- ============================================================================
-- GAMERS ID — FCM PUSH NOTIFICATIONS SQL MIGRATION & WEBHOOK TRIGGERS
-- File: supabase_push_notifications.sql
--
-- Run this script in Supabase SQL Editor.
-- Edge Function auth (`send-push-notification` verifies `x-push-webhook-secret`,
-- `SUPABASE_SERVICE_ROLE_KEY`, or a valid Supabase Auth user JWT in code):
--   1. Set `PUSH_WEBHOOK_SECRET` in Supabase Edge Function secrets.
--   2. Set matching Postgres DB setting:
--        ALTER DATABASE postgres SET "app.settings.push_webhook_secret" = '<secret>';
--      (Or set a valid JWT `app.settings.service_role_key` if keeping gateway JWT checks.)
--   3. Deploy with in-function auth verification:
--        supabase functions deploy send-push-notification --no-verify-jwt
-- ============================================================================

-- 1. Add fcm_token column to users and profiles tables (if not already present)
ALTER TABLE IF EXISTS public.users
  ADD COLUMN IF NOT EXISTS fcm_token text;

ALTER TABLE IF EXISTS public.profiles
  ADD COLUMN IF NOT EXISTS fcm_token text;

CREATE INDEX IF NOT EXISTS idx_users_fcm_token
  ON public.users (fcm_token)
  WHERE fcm_token IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_profiles_fcm_token
  ON public.profiles (fcm_token)
  WHERE fcm_token IS NOT NULL;

-- 2. Dedicated multi-device FCM tokens table linked to auth.uid()
CREATE TABLE IF NOT EXISTS public.user_fcm_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  fcm_token text NOT NULL,
  platform text NOT NULL DEFAULT 'android',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT user_fcm_tokens_user_token_unique UNIQUE (user_id, fcm_token)
);

CREATE INDEX IF NOT EXISTS idx_user_fcm_tokens_user_id
  ON public.user_fcm_tokens (user_id);

CREATE INDEX IF NOT EXISTS idx_user_fcm_tokens_token
  ON public.user_fcm_tokens (fcm_token);

-- 3. Row Level Security (RLS) policies on user_fcm_tokens
ALTER TABLE public.user_fcm_tokens ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  DROP POLICY IF EXISTS "Users can view own FCM tokens" ON public.user_fcm_tokens;
  CREATE POLICY "Users can view own FCM tokens"
    ON public.user_fcm_tokens
    FOR SELECT
    USING (auth.uid() = user_id);

  DROP POLICY IF EXISTS "Users can insert own FCM tokens" ON public.user_fcm_tokens;
  CREATE POLICY "Users can insert own FCM tokens"
    ON public.user_fcm_tokens
    FOR INSERT
    WITH CHECK (auth.uid() = user_id);

  DROP POLICY IF EXISTS "Users can update own FCM tokens" ON public.user_fcm_tokens;
  CREATE POLICY "Users can update own FCM tokens"
    ON public.user_fcm_tokens
    FOR UPDATE
    USING (auth.uid() = user_id)
    WITH CHECK (auth.uid() = user_id);

  DROP POLICY IF EXISTS "Users can delete own FCM tokens" ON public.user_fcm_tokens;
  CREATE POLICY "Users can delete own FCM tokens"
    ON public.user_fcm_tokens
    FOR DELETE
    USING (auth.uid() = user_id);
EXCEPTION
  WHEN OTHERS THEN NULL;
END $$;

-- 4. Enable pg_net extension for asynchronous Edge Function webhook triggers
CREATE EXTENSION IF NOT EXISTS pg_net WITH SCHEMA extensions;

-- 5. Dedicated trigger function for `public.direct_messages` (and legacy `public.messages`)
--    Decodes embedded `[[GM_META:...]]` group metadata, resolves recipient aliases
--    and real `sender_name` from `profiles`/`users`, authenticates via
--    `x-push-webhook-secret` or a valid JWT `app.settings.service_role_key`
--    (never sending `sb_publishable_...` as a Bearer JWT), and logs non-2xx
--    `pg_net` responses or trigger errors instead of silently swallowing them.
CREATE OR REPLACE FUNCTION public.notify_on_direct_message()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  edge_url text := COALESCE(
    NULLIF(trim(COALESCE(current_setting('app.settings.edge_function_push_url', true), '')), ''),
    'https://dxdkitnroypbblazblja.supabase.co/functions/v1/send-push-notification'
  );
  webhook_secret text := NULLIF(
    trim(COALESCE(current_setting('app.settings.push_webhook_secret', true), '')),
    ''
  );
  service_role_key text := NULLIF(
    trim(COALESCE(current_setting('app.settings.service_role_key', true), '')),
    ''
  );
  has_valid_jwt boolean := false;
  row_json jsonb := to_jsonb(NEW);
  sender_txt text := trim(COALESCE(row_json->>'sender_id', ''));
  receiver_txt text := trim(COALESCE(row_json->>'receiver_id', ''));
  msg_id_txt text := trim(COALESCE(row_json->>'id', ''));
  msg_txt text := COALESCE(row_json->>'message', row_json->>'text', row_json->>'content', '');
  clean_msg_txt text := '';
  meta_b64 text := '';
  meta_json jsonb := '{}'::jsonb;
  group_id_txt text := '';
  group_name_txt text := '';
  group_msg_id_txt text := '';
  is_sys_msg boolean := false;
  effective_type text := 'direct_message';
  sender_display_name text := trim(COALESCE(row_json->>'sender_name', ''));
  sender_avatar_url text := trim(COALESCE(row_json->>'sender_avatar', ''));
  candidate_name text := '';
  recipient_aliases_json jsonb := '[]'::jsonb;
  enriched_record jsonb;
  data_payload jsonb;
  req_headers jsonb;
  req_id bigint;
  resp_rec record;
BEGIN
  -- Skip missing receiver, self-messages, and silent group sync metadata rows
  IF receiver_txt = '' OR (sender_txt <> '' AND lower(sender_txt) = lower(receiver_txt)) THEN
    RETURN NEW;
  END IF;

  IF position('[[DM_GROUP_SYNC]]' in msg_txt) > 0 THEN
    RETURN NEW;
  END IF;

  -- Decode embedded `[[GM_META:<base64-utf8-json>]]` metadata if present
  BEGIN
    meta_b64 := substring(msg_txt from '\[\[GM_META:([A-Za-z0-9+/=_-]+)\]\]');
    clean_msg_txt := trim(regexp_replace(msg_txt, E'(\u200B\u2063)?\\[\\[GM_META:[A-Za-z0-9+/=_-]+\\]\\](\u2063\u200B)?', '', 'g'));
    IF meta_b64 IS NOT NULL AND meta_b64 <> '' THEN
      meta_b64 := replace(replace(meta_b64, '-', '+'), '_', '/');
      meta_b64 := rpad(meta_b64, ((length(meta_b64) + 3) / 4) * 4, '=');
      meta_json := convert_from(decode(meta_b64, 'base64'), 'UTF8')::jsonb;
    END IF;
  EXCEPTION
    WHEN OTHERS THEN
      meta_json := '{}'::jsonb;
      clean_msg_txt := trim(msg_txt);
  END;

  IF (meta_json ? 'grp_sync') AND clean_msg_txt = '' THEN
    RETURN NEW;
  END IF;

  group_id_txt := trim(COALESCE(row_json->>'group_id', meta_json->>'grp_id', ''));
  group_name_txt := trim(COALESCE(row_json->>'group_name', meta_json->>'grp_name', ''));
  group_msg_id_txt := trim(COALESCE(row_json->>'group_message_id', meta_json->>'grp_msg_id', ''));
  BEGIN
    is_sys_msg := COALESCE(
      NULLIF(row_json->>'is_system_message', '')::boolean,
      NULLIF(meta_json->>'sys', '')::boolean,
      false
    );
  EXCEPTION
    WHEN OTHERS THEN
      is_sys_msg := false;
  END;

  IF group_id_txt <> '' THEN
    effective_type := 'group_message';
  ELSE
    effective_type := 'direct_message';
  END IF;

  -- Validate trigger auth configuration (NEVER send sb_publishable_* as Bearer JWT)
  IF service_role_key IS NOT NULL AND service_role_key LIKE 'sb_publishable_%' THEN
    RAISE WARNING '[notify_on_direct_message] Ignoring sb_publishable_ key in app.settings.service_role_key; configure app.settings.push_webhook_secret or a valid JWT service role key.';
    service_role_key := NULL;
  END IF;
  has_valid_jwt := service_role_key IS NOT NULL AND service_role_key LIKE 'eyJ%';

  IF webhook_secret IS NULL AND NOT has_valid_jwt THEN
    RAISE WARNING '[notify_on_direct_message] Skipping pg_net push for msg_id=%: neither app.settings.push_webhook_secret nor a valid JWT app.settings.service_role_key is configured.', msg_id_txt;
    RETURN NEW;
  END IF;

  -- Reject generated placeholder names like "User_bb2b0" or "Gamer" so real profile names are resolved
  IF sender_display_name = '' THEN
    sender_display_name := trim(COALESCE(meta_json->>'s_name', ''));
  END IF;
  IF sender_avatar_url = '' THEN
    sender_avatar_url := trim(COALESCE(meta_json->>'s_avt', ''));
  END IF;
  IF sender_display_name ~* '^(user|gamer)[_-]?[a-f0-9]{4,}$'
     OR lower(sender_display_name) IN ('gamer', 'player', 'user', 'unknown') THEN
    sender_display_name := '';
  END IF;

  -- Step 1: Resolve real sender display name & avatar from `public.profiles` FIRST
  IF (sender_display_name = '' OR sender_avatar_url = '') AND sender_txt <> '' AND to_regclass('public.profiles') IS NOT NULL THEN
    BEGIN
      SELECT
        COALESCE(
          NULLIF(CASE WHEN trim(COALESCE(to_jsonb(p)->>'display_name', '')) ~* '^(user|gamer|player)[_-]?[a-f0-9]{4,}$'
                           OR lower(trim(COALESCE(to_jsonb(p)->>'display_name', ''))) IN ('gamer', 'player', 'user', 'unknown')
                      THEN '' ELSE trim(COALESCE(to_jsonb(p)->>'display_name', '')) END, ''),
          NULLIF(CASE WHEN trim(COALESCE(to_jsonb(p)->>'full_name', '')) ~* '^(user|gamer|player)[_-]?[a-f0-9]{4,}$'
                           OR lower(trim(COALESCE(to_jsonb(p)->>'full_name', ''))) IN ('gamer', 'player', 'user', 'unknown')
                      THEN '' ELSE trim(COALESCE(to_jsonb(p)->>'full_name', '')) END, ''),
          NULLIF(CASE WHEN trim(COALESCE(to_jsonb(p)->>'username', '')) ~* '^(user|gamer|player)[_-]?[a-f0-9]{4,}$'
                           OR lower(trim(COALESCE(to_jsonb(p)->>'username', ''))) IN ('gamer', 'player', 'user', 'unknown')
                      THEN '' ELSE trim(COALESCE(to_jsonb(p)->>'username', '')) END, ''),
          ''
        ),
        COALESCE(
          NULLIF(trim(COALESCE(to_jsonb(p)->>'avatar_url', '')), ''),
          NULLIF(trim(COALESCE(to_jsonb(p)->>'photo_url', '')), ''),
          sender_avatar_url
        )
      INTO candidate_name, sender_avatar_url
      FROM public.profiles p
      WHERE p.id::text = sender_txt
      LIMIT 1;
      IF sender_display_name = '' AND COALESCE(candidate_name, '') <> '' THEN
        sender_display_name := candidate_name;
      END IF;
    EXCEPTION
      WHEN OTHERS THEN NULL;
    END;
  END IF;

  -- Step 2: Fallback to `public.users` (also rejecting generated User_xxxxx placeholders)
  IF (sender_display_name = '' OR sender_avatar_url = '') AND sender_txt <> '' AND to_regclass('public.users') IS NOT NULL THEN
    BEGIN
      candidate_name := '';
      SELECT
        COALESCE(
          NULLIF(CASE WHEN trim(COALESCE(to_jsonb(u)->>'display_name', '')) ~* '^(user|gamer|player)[_-]?[a-f0-9]{4,}$'
                           OR lower(trim(COALESCE(to_jsonb(u)->>'display_name', ''))) IN ('gamer', 'player', 'user', 'unknown')
                      THEN '' ELSE trim(COALESCE(to_jsonb(u)->>'display_name', '')) END, ''),
          NULLIF(CASE WHEN trim(COALESCE(to_jsonb(u)->>'full_name', '')) ~* '^(user|gamer|player)[_-]?[a-f0-9]{4,}$'
                           OR lower(trim(COALESCE(to_jsonb(u)->>'full_name', ''))) IN ('gamer', 'player', 'user', 'unknown')
                      THEN '' ELSE trim(COALESCE(to_jsonb(u)->>'full_name', '')) END, ''),
          NULLIF(CASE WHEN trim(COALESCE(to_jsonb(u)->>'username', '')) ~* '^(user|gamer|player)[_-]?[a-f0-9]{4,}$'
                           OR lower(trim(COALESCE(to_jsonb(u)->>'username', ''))) IN ('gamer', 'player', 'user', 'unknown')
                      THEN '' ELSE trim(COALESCE(to_jsonb(u)->>'username', '')) END, ''),
          ''
        ),
        COALESCE(
          NULLIF(trim(COALESCE(to_jsonb(u)->>'avatar_url', '')), ''),
          NULLIF(trim(COALESCE(to_jsonb(u)->>'photo_url', '')), ''),
          sender_avatar_url
        )
      INTO candidate_name, sender_avatar_url
      FROM public.users u
      WHERE u.id::text = sender_txt OR COALESCE(to_jsonb(u)->>'uid', '') = sender_txt
      LIMIT 1;
      IF sender_display_name = '' AND COALESCE(candidate_name, '') <> '' THEN
        sender_display_name := candidate_name;
      END IF;
    EXCEPTION
      WHEN OTHERS THEN NULL;
    END;
  END IF;

  IF sender_display_name = '' THEN
    sender_display_name := 'Gamer';
  END IF;

  -- Step 3: Collect recipient alias IDs (`users.id` and `users.uid`) so Edge Function
  -- always finds tokens stored under `auth.uid()` even if `receiver_id` is `users.id`.
  recipient_aliases_json := jsonb_build_array(receiver_txt);
  IF to_regclass('public.users') IS NOT NULL THEN
    BEGIN
      SELECT COALESCE(jsonb_agg(DISTINCT alias_val), jsonb_build_array(receiver_txt))
      INTO recipient_aliases_json
      FROM (
        SELECT receiver_txt AS alias_val
        UNION
        SELECT trim(u.id::text)
        FROM public.users u
        WHERE u.id::text = receiver_txt OR COALESCE(to_jsonb(u)->>'uid', '') = receiver_txt
        UNION
        SELECT trim(COALESCE(to_jsonb(u)->>'uid', ''))
        FROM public.users u
        WHERE u.id::text = receiver_txt OR COALESCE(to_jsonb(u)->>'uid', '') = receiver_txt
      ) aliases
      WHERE alias_val IS NOT NULL AND alias_val <> '';
    EXCEPTION
      WHEN OTHERS THEN
        recipient_aliases_json := jsonb_build_array(receiver_txt);
    END;
  END IF;

  data_payload := jsonb_build_object(
    'type', effective_type,
    'sender_id', sender_txt,
    'receiver_id', receiver_txt,
    'message_id', msg_id_txt,
    'sender_name', sender_display_name,
    'sender_avatar', sender_avatar_url
  );
  IF group_id_txt <> '' THEN
    data_payload := data_payload || jsonb_build_object(
      'group_id', group_id_txt,
      'group_name', group_name_txt,
      'group_message_id', group_msg_id_txt
    );
  END IF;

  enriched_record := row_json || jsonb_build_object(
    'type', effective_type,
    'message_id', msg_id_txt,
    'sender_id', sender_txt,
    'receiver_id', receiver_txt,
    'user_id', receiver_txt,
    'recipient_aliases', recipient_aliases_json,
    'sender_name', sender_display_name,
    'sender_avatar', sender_avatar_url,
    'is_system_message', is_sys_msg,
    'data', data_payload
  );
  IF group_id_txt <> '' THEN
    enriched_record := enriched_record || jsonb_build_object(
      'group_id', group_id_txt,
      'group_name', group_name_txt,
      'group_message_id', group_msg_id_txt
    );
  END IF;

  req_headers := jsonb_build_object('Content-Type', 'application/json');
  IF webhook_secret IS NOT NULL THEN
    req_headers := req_headers || jsonb_build_object('x-push-webhook-secret', webhook_secret);
  END IF;
  IF has_valid_jwt THEN
    req_headers := req_headers || jsonb_build_object(
      'apikey', service_role_key,
      'Authorization', 'Bearer ' || service_role_key
    );
  END IF;

  SELECT net.http_post(
    url := edge_url,
    headers := req_headers,
    body := jsonb_build_object(
      'type', effective_type,
      'notification_type', effective_type,
      'event', TG_OP,
      'table', TG_TABLE_NAME,
      'schema', TG_TABLE_SCHEMA,
      'id', msg_id_txt,
      'sender_id', sender_txt,
      'receiver_id', receiver_txt,
      'user_id', receiver_txt,
      'recipient_aliases', recipient_aliases_json,
      'message_id', msg_id_txt,
      'sender_name', sender_display_name,
      'group_id', NULLIF(group_id_txt, ''),
      'group_name', NULLIF(group_name_txt, ''),
      'group_message_id', NULLIF(group_msg_id_txt, ''),
      'is_system_message', is_sys_msg,
      'data', data_payload,
      'record', enriched_record
    )
  ) INTO req_id;

  -- Log any recent non-2xx pg_net responses (non-blocking PK window check)
  BEGIN
    FOR resp_rec IN
      SELECT id, status_code, error_msg, left(COALESCE(content, ''), 300) AS content_preview
      FROM net._http_response
      WHERE id BETWEEN GREATEST(req_id - 5, 1) AND req_id
        AND (error_msg IS NOT NULL OR status_code IS NULL OR status_code < 200 OR status_code >= 300)
    LOOP
      RAISE WARNING '[notify_on_direct_message] pg_net non-2xx push response: req_id=%, status=%, error=%, body=%',
        resp_rec.id, resp_rec.status_code, resp_rec.error_msg, resp_rec.content_preview;
    END LOOP;
  EXCEPTION
    WHEN OTHERS THEN NULL;
  END;

  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    -- Never block the primary INSERT, but always surface the error in Postgres logs
    RAISE WARNING '[notify_on_direct_message] Push trigger error (SQLSTATE %): %', SQLSTATE, SQLERRM;
    RETURN NEW;
END;
$$;

-- 6. General trigger function for `public.notifications`
CREATE OR REPLACE FUNCTION public.trigger_send_push_notification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  edge_url text := COALESCE(
    NULLIF(trim(COALESCE(current_setting('app.settings.edge_function_push_url', true), '')), ''),
    'https://dxdkitnroypbblazblja.supabase.co/functions/v1/send-push-notification'
  );
  webhook_secret text := NULLIF(
    trim(COALESCE(current_setting('app.settings.push_webhook_secret', true), '')),
    ''
  );
  service_role_key text := NULLIF(
    trim(COALESCE(current_setting('app.settings.service_role_key', true), '')),
    ''
  );
  has_valid_jwt boolean := false;
  row_json jsonb := to_jsonb(NEW);
  notif_id_txt text := trim(COALESCE(row_json->>'id', ''));
  notif_type_txt text := trim(COALESCE(row_json->>'type', ''));
  req_headers jsonb;
  req_id bigint;
  resp_rec record;
BEGIN
  IF service_role_key IS NOT NULL AND service_role_key LIKE 'sb_publishable_%' THEN
    RAISE WARNING '[trigger_send_push_notification] Ignoring sb_publishable_ key in app.settings.service_role_key; configure app.settings.push_webhook_secret or a valid JWT service role key.';
    service_role_key := NULL;
  END IF;
  has_valid_jwt := service_role_key IS NOT NULL AND service_role_key LIKE 'eyJ%';

  IF webhook_secret IS NULL AND NOT has_valid_jwt THEN
    RAISE WARNING '[trigger_send_push_notification] Skipping pg_net push for notif_id=%: neither app.settings.push_webhook_secret nor a valid JWT app.settings.service_role_key is configured.', notif_id_txt;
    RETURN NEW;
  END IF;

  req_headers := jsonb_build_object('Content-Type', 'application/json');
  IF webhook_secret IS NOT NULL THEN
    req_headers := req_headers || jsonb_build_object('x-push-webhook-secret', webhook_secret);
  END IF;
  IF has_valid_jwt THEN
    req_headers := req_headers || jsonb_build_object(
      'apikey', service_role_key,
      'Authorization', 'Bearer ' || service_role_key
    );
  END IF;

  SELECT net.http_post(
    url := edge_url,
    headers := req_headers,
    body := jsonb_build_object(
      'type', TG_OP,
      'notification_type', NULLIF(notif_type_txt, ''),
      'id', NULLIF(notif_id_txt, ''),
      'table', TG_TABLE_NAME,
      'schema', TG_TABLE_SCHEMA,
      'record', row_json
    )
  ) INTO req_id;

  -- Log any recent non-2xx pg_net responses (non-blocking PK window check)
  BEGIN
    FOR resp_rec IN
      SELECT id, status_code, error_msg, left(COALESCE(content, ''), 300) AS content_preview
      FROM net._http_response
      WHERE id BETWEEN GREATEST(req_id - 5, 1) AND req_id
        AND (error_msg IS NOT NULL OR status_code IS NULL OR status_code < 200 OR status_code >= 300)
    LOOP
      RAISE WARNING '[trigger_send_push_notification] pg_net non-2xx push response: req_id=%, status=%, error=%, body=%',
        resp_rec.id, resp_rec.status_code, resp_rec.error_msg, resp_rec.content_preview;
    END LOOP;
  EXCEPTION
    WHEN OTHERS THEN NULL;
  END;

  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    -- Never block the primary INSERT, but always surface the error in Postgres logs
    RAISE WARNING '[trigger_send_push_notification] Push trigger error (SQLSTATE %): %', SQLSTATE, SQLERRM;
    RETURN NEW;
END;
$$;

-- 7. Attach AFTER INSERT triggers cleanly (dropping any older duplicate trigger names)
DO $$
BEGIN
  IF to_regclass('public.notifications') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS on_notification_inserted_send_push ON public.notifications;
    CREATE TRIGGER on_notification_inserted_send_push
      AFTER INSERT ON public.notifications
      FOR EACH ROW
      EXECUTE FUNCTION public.trigger_send_push_notification();
  END IF;

  IF to_regclass('public.direct_messages') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS on_direct_message_inserted_send_push ON public.direct_messages;
    DROP TRIGGER IF EXISTS notify_on_direct_message_trigger ON public.direct_messages;
    DROP TRIGGER IF EXISTS trg_notify_on_direct_message ON public.direct_messages;
    CREATE TRIGGER trg_notify_on_direct_message
      AFTER INSERT ON public.direct_messages
      FOR EACH ROW
      EXECUTE FUNCTION public.notify_on_direct_message();
  END IF;

  IF to_regclass('public.messages') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS on_legacy_message_inserted_send_push ON public.messages;
    DROP TRIGGER IF EXISTS trg_notify_on_legacy_direct_message ON public.messages;
    CREATE TRIGGER trg_notify_on_legacy_direct_message
      AFTER INSERT ON public.messages
      FOR EACH ROW
      EXECUTE FUNCTION public.notify_on_direct_message();
  END IF;
END $$;
