-- =============================================================================
-- Gamers ID — Facebook-Style Multi-Reaction & Feed Comments Migration
-- Supports user posts, reposts, Steam Gaming News, Free Fire, and Destructoid cards
-- =============================================================================

-- 1. Dedicated multi-reaction table (post_id is TEXT to support both UUID posts and news IDs)
CREATE TABLE IF NOT EXISTS public.post_reactions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  post_id TEXT NOT NULL,
  user_id TEXT NOT NULL,
  username TEXT,
  user_avatar TEXT,
  reaction_type TEXT NOT NULL DEFAULT 'like'
    CHECK (reaction_type IN ('like', 'love', 'haha', 'wow', 'sad', 'angry')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (post_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_post_reactions_post_id
  ON public.post_reactions (post_id);

CREATE INDEX IF NOT EXISTS idx_post_reactions_post_type
  ON public.post_reactions (post_id, reaction_type);

CREATE INDEX IF NOT EXISTS idx_post_reactions_user_id
  ON public.post_reactions (user_id);

ALTER TABLE public.post_reactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public Read post_reactions" ON public.post_reactions;
CREATE POLICY "Public Read post_reactions"
  ON public.post_reactions FOR SELECT USING (true);

DROP POLICY IF EXISTS "Public Insert post_reactions" ON public.post_reactions;
CREATE POLICY "Public Insert post_reactions"
  ON public.post_reactions FOR INSERT WITH CHECK (true);

DROP POLICY IF EXISTS "Public Update post_reactions" ON public.post_reactions;
CREATE POLICY "Public Update post_reactions"
  ON public.post_reactions FOR UPDATE USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Public Delete post_reactions" ON public.post_reactions;
CREATE POLICY "Public Delete post_reactions"
  ON public.post_reactions FOR DELETE USING (true);

-- 2. Upgrade existing likes table for backward compatibility
ALTER TABLE public.likes
  ADD COLUMN IF NOT EXISTS reaction_type TEXT NOT NULL DEFAULT 'like';

ALTER TABLE public.likes
  ADD COLUMN IF NOT EXISTS user_avatar TEXT;

DROP POLICY IF EXISTS "Public Update likes" ON public.likes;
CREATE POLICY "Public Update likes"
  ON public.likes FOR UPDATE USING (true) WITH CHECK (true);

-- 3. Ensure comments table supports fast lookup and avatars across posts and news cards
ALTER TABLE public.comments
  ADD COLUMN IF NOT EXISTS user_avatar TEXT;

CREATE INDEX IF NOT EXISTS idx_comments_post_id_created
  ON public.comments (post_id, created_at);

DROP POLICY IF EXISTS "Public Delete comments" ON public.comments;
CREATE POLICY "Public Delete comments"
  ON public.comments FOR DELETE USING (true);
