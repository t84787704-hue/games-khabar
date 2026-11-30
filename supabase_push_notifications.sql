-- ============================================================================
-- GAMERS ID — FCM PUSH NOTIFICATIONS SQL MIGRATION & WEBHOOK TRIGGER
-- File: supabase_push_notifications.sql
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

-- 5. Trigger function that forwards newly inserted notifications (or direct messages)
--    to the `send-push-notification` Supabase Edge Function for background FCM delivery.
--    Note: Replace <PROJECT_REF> and <SERVICE_ROLE_OR_ANON_KEY> below if configuring via SQL,
--    or attach a Supabase Database Webhook in Dashboard -> Database -> Webhooks ->
--    Table: `notifications` (Events: INSERT) -> Edge Function: `send-push-notification`.
CREATE OR REPLACE FUNCTION public.trigger_send_push_notification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  edge_url text := current_setting('app.settings.edge_function_push_url', true);
  auth_key text := current_setting('app.settings.service_role_key', true);
BEGIN
  IF edge_url IS NOT NULL AND edge_url <> '' THEN
    PERFORM net.http_post(
      url := edge_url,
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'Authorization', 'Bearer ' || COALESCE(auth_key, '')
      ),
      body := jsonb_build_object(
        'type', TG_OP,
        'table', TG_TABLE_NAME,
        'schema', TG_TABLE_SCHEMA,
        'record', row_to_json(NEW)
      )
    );
  END IF;
  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    -- Never block the primary INSERT if the webhook call fails
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_notification_inserted_send_push ON public.notifications;
CREATE TRIGGER on_notification_inserted_send_push
  AFTER INSERT ON public.notifications
  FOR EACH ROW
  EXECUTE FUNCTION public.trigger_send_push_notification();
