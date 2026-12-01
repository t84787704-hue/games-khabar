-- ============================================================================
-- SUPABASE LIVE STREAMING SCHEMA, RLS POLICIES, RPC & REALTIME SETUP
-- File: supabase_live_streams.sql
--
-- Supports YouTube / TikTok-style real-time video & audio Live Streaming
-- using LiveKit WebRTC + Supabase Realtime + FCM Push Notifications.
-- Run this script in your Supabase Dashboard -> SQL Editor.
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- 1. Create public.live_streams table
CREATE TABLE IF NOT EXISTS public.live_streams (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    host_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    room_name TEXT NOT NULL UNIQUE,
    title TEXT NOT NULL DEFAULT 'Live Gaming Stream',
    game_name TEXT DEFAULT 'Free Fire',
    host_name TEXT DEFAULT 'Gamer',
    host_avatar TEXT DEFAULT '',
    thumbnail_url TEXT DEFAULT '',
    status TEXT NOT NULL DEFAULT 'live' CHECK (status IN ('live', 'ended')),
    viewer_count INT NOT NULL DEFAULT 0,
    likes_count INT NOT NULL DEFAULT 0,
    started_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    ended_at TIMESTAMPTZ
);

-- Safely ensure optional denormalized/UX columns exist if table already existed
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS game_name TEXT DEFAULT 'Free Fire';
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS host_name TEXT DEFAULT 'Gamer';
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS host_avatar TEXT DEFAULT '';
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS thumbnail_url TEXT DEFAULT '';
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS viewer_count INT NOT NULL DEFAULT 0;
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS likes_count INT NOT NULL DEFAULT 0;
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS started_at TIMESTAMPTZ NOT NULL DEFAULT NOW();
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS ended_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS idx_live_streams_status_started
    ON public.live_streams(status, started_at DESC);
CREATE INDEX IF NOT EXISTS idx_live_streams_host_id
    ON public.live_streams(host_id);
CREATE INDEX IF NOT EXISTS idx_live_streams_room_name
    ON public.live_streams(room_name);

-- 2. Create public.stream_messages table for real-time scrolling live chat overlay
CREATE TABLE IF NOT EXISTS public.stream_messages (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    stream_id UUID NOT NULL REFERENCES public.live_streams(id) ON DELETE CASCADE,
    sender_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    sender_name TEXT DEFAULT 'Gamer',
    sender_avatar TEXT DEFAULT '',
    message TEXT NOT NULL,
    message_type TEXT NOT NULL DEFAULT 'chat', -- 'chat' | 'reaction' | 'join' | 'system'
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.stream_messages ADD COLUMN IF NOT EXISTS sender_name TEXT DEFAULT 'Gamer';
ALTER TABLE public.stream_messages ADD COLUMN IF NOT EXISTS sender_avatar TEXT DEFAULT '';
ALTER TABLE public.stream_messages ADD COLUMN IF NOT EXISTS message_type TEXT NOT NULL DEFAULT 'chat';

CREATE INDEX IF NOT EXISTS idx_stream_messages_stream_created
    ON public.stream_messages(stream_id, created_at ASC);

-- 3. Row Level Security (RLS) on public.live_streams
ALTER TABLE public.live_streams ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Authenticated users can read live streams" ON public.live_streams;
CREATE POLICY "Authenticated users can read live streams"
    ON public.live_streams
    FOR SELECT
    TO authenticated, anon
    USING (true);

DROP POLICY IF EXISTS "Host can create own live stream" ON public.live_streams;
CREATE POLICY "Host can create own live stream"
    ON public.live_streams
    FOR INSERT
    TO authenticated
    WITH CHECK (
        auth.uid() = host_id
        AND EXISTS (
            SELECT 1 FROM public.users u
            WHERE (u.id::text = auth.uid()::text OR u.uid::text = auth.uid()::text)
              AND (COALESCE(u.is_verified, false) = true OR LOWER(COALESCE(u.blue_tick_status, '')) = 'approved')
        )
    );

DROP POLICY IF EXISTS "Host can update or end own live stream" ON public.live_streams;
CREATE POLICY "Host can update or end own live stream"
    ON public.live_streams
    FOR UPDATE
    TO authenticated
    USING (auth.uid() = host_id)
    WITH CHECK (auth.uid() = host_id);

DROP POLICY IF EXISTS "Host can delete own live stream" ON public.live_streams;
CREATE POLICY "Host can delete own live stream"
    ON public.live_streams
    FOR DELETE
    TO authenticated
    USING (auth.uid() = host_id);

GRANT SELECT ON public.live_streams TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON public.live_streams TO authenticated;

-- 4. Row Level Security (RLS) on public.stream_messages
ALTER TABLE public.stream_messages ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Authenticated users can read stream messages" ON public.stream_messages;
CREATE POLICY "Authenticated users can read stream messages"
    ON public.stream_messages
    FOR SELECT
    TO authenticated, anon
    USING (true);

DROP POLICY IF EXISTS "Authenticated users can send stream messages" ON public.stream_messages;
CREATE POLICY "Authenticated users can send stream messages"
    ON public.stream_messages
    FOR INSERT
    TO authenticated
    WITH CHECK (
        auth.uid() = sender_id
        AND EXISTS (
            SELECT 1 FROM public.live_streams ls
            WHERE ls.id = stream_id AND ls.status = 'live'
        )
    );

GRANT SELECT ON public.stream_messages TO anon, authenticated;
GRANT INSERT ON public.stream_messages TO authenticated;

-- 5. Safe SECURITY DEFINER RPC functions for viewer count & heart reaction updates
--    (so viewers can increment/decrement viewer_count and likes_count while
--    direct table UPDATE RLS remains strictly locked to auth.uid() = host_id)
CREATE OR REPLACE FUNCTION public.adjust_live_stream_viewers(
    p_stream_id UUID,
    p_delta INT
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_new_count INT;
BEGIN
    UPDATE public.live_streams
    SET viewer_count = GREATEST(0, COALESCE(viewer_count, 0) + p_delta)
    WHERE id = p_stream_id AND status = 'live'
    RETURNING viewer_count INTO v_new_count;

    RETURN COALESCE(v_new_count, 0);
END;
$$;

GRANT EXECUTE ON FUNCTION public.adjust_live_stream_viewers(UUID, INT) TO authenticated;

CREATE OR REPLACE FUNCTION public.increment_live_stream_likes(
    p_stream_id UUID,
    p_delta INT DEFAULT 1
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_new_likes INT;
BEGIN
    UPDATE public.live_streams
    SET likes_count = GREATEST(0, COALESCE(likes_count, 0) + GREATEST(1, p_delta))
    WHERE id = p_stream_id AND status = 'live'
    RETURNING likes_count INTO v_new_likes;

    RETURN COALESCE(v_new_likes, 0);
END;
$$;

GRANT EXECUTE ON FUNCTION public.increment_live_stream_likes(UUID, INT) TO authenticated;

-- 6. Automatically mark any previous lingering 'live' streams by the same host as 'ended'
--    before inserting a new live stream.
CREATE OR REPLACE FUNCTION public.cleanup_previous_host_live_streams()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    UPDATE public.live_streams
    SET status = 'ended',
        ended_at = NOW()
    WHERE host_id = NEW.host_id
      AND status = 'live'
      AND id <> NEW.id;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_cleanup_previous_host_live_streams ON public.live_streams;
CREATE TRIGGER trg_cleanup_previous_host_live_streams
BEFORE INSERT ON public.live_streams
FOR EACH ROW
EXECUTE FUNCTION public.cleanup_previous_host_live_streams();

-- 7. Enable Supabase Realtime CDC on public.live_streams and public.stream_messages
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_publication_tables
        WHERE pubname = 'supabase_realtime' AND tablename = 'live_streams'
    ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.live_streams;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_publication_tables
        WHERE pubname = 'supabase_realtime' AND tablename = 'stream_messages'
    ) THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.stream_messages;
    END IF;
EXCEPTION
    WHEN OTHERS THEN NULL;
END $$;
