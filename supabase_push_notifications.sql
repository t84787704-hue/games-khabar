-- ============================================================================
-- GAMERS ID — FCM PUSH NOTIFICATIONS SQL MIGRATION & WEBHOOK TRIGGERS
-- File: supabase_push_notifications.sql
--
-- Run this script in Supabase SQL Editor.
-- Keep JWT verification ENABLED on `send-push-notification`:
--   supabase functions deploy send-push-notification
-- For DB trigger invocations with JWT verification enabled, ensure
-- `app.settings.service_role_key` is set on your database if you want the
-- Postgres trigger to call the function directly in addition to the app client.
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
--    Explicitly passes `type = 'direct_message'`, `sender_id`, `receiver_id`, and
--    `message_id` (plus real `sender_name` resolved from `profiles` first, ignoring
--    generated `User_xxxxx` placeholders) while keeping Edge Function JWT verification intact.
CREATE OR REPLACE FUNCTION public.notify_on_direct_message()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  edge_url text := COALESCE(
    NULLIF(current_setting('app.settings.edge_function_push_url', true), ''),
    'https://dxdkitnroypbblazblja.supabase.co/functions/v1/send-push-notification'
  );
  auth_key text := COALESCE(
    NULLIF(current_setting('app.settings.service_role_key', true), ''),
    'sb_publishable_gL8ImGd6TS-gdPOr92leHQ_Cwjiw25Y'
  );
  row_json jsonb := to_jsonb(NEW);
  sender_txt text := trim(COALESCE(row_json->>'sender_id', ''));
  receiver_txt text := trim(COALESCE(row_json->>'receiver_id', ''));
  msg_id_txt text := trim(COALESCE(row_json->>'id', ''));
  msg_txt text := COALESCE(row_json->>'message', row_json->>'text', row_json->>'content', '');
  sender_display_name text := trim(COALESCE(row_json->>'sender_name', ''));
  sender_avatar_url text := trim(COALESCE(row_json->>'sender_avatar', ''));
  candidate_name text := '';
  enriched_record jsonb;
  data_payload jsonb;
  req_headers jsonb;
BEGIN
  -- Skip missing receiver, self-messages, and silent group sync metadata rows
  IF receiver_txt = '' OR (sender_txt <> '' AND lower(sender_txt) = lower(receiver_txt)) THEN
    RETURN NEW;
  END IF;

  IF position('[[DM_GROUP_SYNC]]' in msg_txt) > 0 THEN
    RETURN NEW;
  END IF;

  -- Reject generated placeholder names like "User_bb2b0" or "Gamer" so real profile names are resolved
  IF sender_display_name ~* '^(user|gamer)[_-]?[a-f0-9]{4,}$'
     OR lower(sender_display_name) IN ('gamer', 'player', 'user', 'unknown') THEN
    sender_display_name := '';
  END IF;

  -- Step 1: Resolve real sender display name & avatar from `public.profiles` FIRST
  -- Uses to_jsonb(p) so optional columns (full_name, display_name, username, avatar_url)
  -- never fail if a column is absent on this database schema.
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

  data_payload := jsonb_build_object(
    'type', 'direct_message',
    'sender_id', sender_txt,
    'receiver_id', receiver_txt,
    'message_id', msg_id_txt,
    'sender_name', sender_display_name,
    'sender_avatar', sender_avatar_url
  );

  enriched_record := row_json || jsonb_build_object(
    'type', 'direct_message',
    'message_id', msg_id_txt,
    'sender_id', sender_txt,
    'receiver_id', receiver_txt,
    'user_id', receiver_txt,
    'sender_name', sender_display_name,
    'sender_avatar', sender_avatar_url,
    'data', data_payload
  );

  req_headers := jsonb_build_object(
    'Content-Type', 'application/json',
    'apikey', auth_key,
    'Authorization', 'Bearer ' || auth_key
  );

  PERFORM net.http_post(
    url := edge_url,
    headers := req_headers,
    body := jsonb_build_object(
      'type', 'direct_message',
      'notification_type', 'direct_message',
      'event', TG_OP,
      'table', TG_TABLE_NAME,
      'schema', TG_TABLE_SCHEMA,
      'sender_id', sender_txt,
      'receiver_id', receiver_txt,
      'user_id', receiver_txt,
      'message_id', msg_id_txt,
      'sender_name', sender_display_name,
      'data', data_payload,
      'record', enriched_record
    )
  );

  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    -- Never block the primary INSERT if the async webhook call fails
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
    NULLIF(current_setting('app.settings.edge_function_push_url', true), ''),
    'https://dxdkitnroypbblazblja.supabase.co/functions/v1/send-push-notification'
  );
  auth_key text := COALESCE(
    NULLIF(current_setting('app.settings.service_role_key', true), ''),
    'sb_publishable_gL8ImGd6TS-gdPOr92leHQ_Cwjiw25Y'
  );
  row_json jsonb := to_jsonb(NEW);
  req_headers jsonb;
BEGIN
  req_headers := jsonb_build_object(
    'Content-Type', 'application/json',
    'apikey', auth_key,
    'Authorization', 'Bearer ' || auth_key
  );

  PERFORM net.http_post(
    url := edge_url,
    headers := req_headers,
    body := jsonb_build_object(
      'type', TG_OP,
      'table', TG_TABLE_NAME,
      'schema', TG_TABLE_SCHEMA,
      'record', row_json
    )
  );

  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    -- Never block the primary INSERT if the async webhook call fails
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
