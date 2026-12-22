-- ============================================================================
-- Gamers ID (Android) — Facebook-Style Multi-Reactions & Unified Comments SQL
-- Safe, idempotent migration compatible with existing public.likes,
-- public.comments, and public.posts tables.
-- Supports UUID community posts/reposts AND TEXT gaming news IDs
-- (Steam Gaming News, Free Fire, Destructoid).
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 1. Primary multi-reaction table: public.post_reactions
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
  CONSTRAINT post_reactions_post_id_user_id_key UNIQUE (post_id, user_id)
);

-- Indexes for fast batch feed hydration, breakdown queries, and user lookups
CREATE INDEX IF NOT EXISTS idx_post_reactions_post_id
  ON public.post_reactions (post_id);

CREATE INDEX IF NOT EXISTS idx_post_reactions_post_type
  ON public.post_reactions (post_id, reaction_type);

CREATE INDEX IF NOT EXISTS idx_post_reactions_user_id
  ON public.post_reactions (user_id);

-- Auto-maintain updated_at on reaction changes
CREATE OR REPLACE FUNCTION public.set_post_reactions_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_post_reactions_updated_at ON public.post_reactions;
CREATE TRIGGER trg_post_reactions_updated_at
  BEFORE UPDATE ON public.post_reactions
  FOR EACH ROW
  EXECUTE FUNCTION public.set_post_reactions_updated_at();

-- Enable RLS on public.post_reactions with authenticated write policies
ALTER TABLE public.post_reactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can read post_reactions" ON public.post_reactions;
CREATE POLICY "Anyone can read post_reactions"
  ON public.post_reactions
  FOR SELECT
  USING (true);

DROP POLICY IF EXISTS "Authenticated users can insert own post_reactions" ON public.post_reactions;
CREATE POLICY "Authenticated users can insert own post_reactions"
  ON public.post_reactions
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid()::text = user_id);

DROP POLICY IF EXISTS "Authenticated users can update own post_reactions" ON public.post_reactions;
CREATE POLICY "Authenticated users can update own post_reactions"
  ON public.post_reactions
  FOR UPDATE
  TO authenticated
  USING (auth.uid()::text = user_id)
  WITH CHECK (auth.uid()::text = user_id);

DROP POLICY IF EXISTS "Authenticated users can delete own post_reactions" ON public.post_reactions;
CREATE POLICY "Authenticated users can delete own post_reactions"
  ON public.post_reactions
  FOR DELETE
  TO authenticated
  USING (auth.uid()::text = user_id);


-- 2. Safe backward-compatible enhancement to existing public.likes table
--    (does not drop, rename, or break any existing columns, rows, or policies)
DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name = 'likes'
  ) THEN
    IF NOT EXISTS (
      SELECT 1
      FROM information_schema.columns
      WHERE table_schema = 'public'
        AND table_name = 'likes'
        AND column_name = 'reaction_type'
    ) THEN
      ALTER TABLE public.likes
        ADD COLUMN reaction_type TEXT NOT NULL DEFAULT 'like';
    END IF;
  END IF;
END $$;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name = 'likes'
  ) THEN
    ALTER TABLE public.likes ENABLE ROW LEVEL SECURITY;

    IF NOT EXISTS (
      SELECT 1 FROM pg_policies
      WHERE schemaname = 'public'
        AND tablename = 'likes'
        AND cmd = 'SELECT'
    ) THEN
      CREATE POLICY "Anyone can read likes"
        ON public.likes
        FOR SELECT
        USING (true);
    END IF;

    IF NOT EXISTS (
      SELECT 1 FROM pg_policies
      WHERE schemaname = 'public'
        AND tablename = 'likes'
        AND policyname = 'Authenticated users can insert own likes'
    ) THEN
      CREATE POLICY "Authenticated users can insert own likes"
        ON public.likes
        FOR INSERT
        TO authenticated
        WITH CHECK (auth.uid()::text = user_id::text);
    END IF;

    IF NOT EXISTS (
      SELECT 1 FROM pg_policies
      WHERE schemaname = 'public'
        AND tablename = 'likes'
        AND policyname = 'Authenticated users can delete own likes'
    ) THEN
      CREATE POLICY "Authenticated users can delete own likes"
        ON public.likes
        FOR DELETE
        TO authenticated
        USING (auth.uid()::text = user_id::text);
    END IF;
  END IF;
END $$;

-- One-time safe dynamic backfill from existing public.likes into public.post_reactions
-- (dynamically checks for optional username / reaction_type / created_at columns
--  so legacy schemas never throw 42703 "column does not exist")
DO $$
DECLARE
  has_username BOOLEAN;
  has_reaction_type BOOLEAN;
  has_created_at BOOLEAN;
  username_expr TEXT;
  reaction_expr TEXT;
  created_at_expr TEXT;
BEGIN
  IF EXISTS (
    SELECT 1
    FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name = 'likes'
  ) THEN
    SELECT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'likes' AND column_name = 'username'
    ) INTO has_username;

    SELECT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'likes' AND column_name = 'reaction_type'
    ) INTO has_reaction_type;

    SELECT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'likes' AND column_name = 'created_at'
    ) INTO has_created_at;

    username_expr := CASE
      WHEN has_username THEN 'l.username::text'
      ELSE 'NULL::text'
    END;

    reaction_expr := CASE
      WHEN has_reaction_type THEN
        $r$CASE
          WHEN COALESCE(l.reaction_type::text, 'like') IN ('like', 'love', 'haha', 'wow', 'sad', 'angry')
            THEN COALESCE(l.reaction_type::text, 'like')
          ELSE 'like'
        END$r$
      ELSE '''like''::text'
    END;

    created_at_expr := CASE
      WHEN has_created_at THEN 'COALESCE(l.created_at, now())'
      ELSE 'now()'
    END;

    EXECUTE format(
      'INSERT INTO public.post_reactions (post_id, user_id, username, reaction_type, created_at)
       SELECT
         l.post_id::text,
         l.user_id::text,
         %s,
         %s,
         %s
       FROM public.likes l
       WHERE l.post_id IS NOT NULL
         AND l.user_id IS NOT NULL
       ON CONFLICT (post_id, user_id) DO NOTHING',
      username_expr,
      reaction_expr,
      created_at_expr
    );
  END IF;
END $$;


-- 3. Safe compatibility & SELECT/WRITE RLS fix for public.comments
--    - Ensures TEXT post_id support (for UUID posts/reposts AND steam_/news IDs)
--    - Ensures user_avatar & username columns exist
--    - CRITICAL: Guarantees public SELECT policy so comments always display!
--    - Uses ::text casts in all RLS policies so UUID and TEXT user_id columns never throw 42883
DO $$
DECLARE
  fk_record RECORD;
  post_id_type TEXT;
  has_created_at BOOLEAN;
BEGIN
  IF EXISTS (
    SELECT 1
    FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name = 'comments'
  ) THEN
    -- Ensure optional display columns exist without touching existing data
    IF NOT EXISTS (
      SELECT 1
      FROM information_schema.columns
      WHERE table_schema = 'public'
        AND table_name = 'comments'
        AND column_name = 'user_avatar'
    ) THEN
      ALTER TABLE public.comments ADD COLUMN user_avatar TEXT;
    END IF;

    IF NOT EXISTS (
      SELECT 1
      FROM information_schema.columns
      WHERE table_schema = 'public'
        AND table_name = 'comments'
        AND column_name = 'username'
    ) THEN
      ALTER TABLE public.comments ADD COLUMN username TEXT;
    END IF;

    -- Safely widen comments.post_id from UUID -> TEXT so Steam/Free Fire/Destructoid
    -- news card IDs work seamlessly alongside UUID community posts & reposts.
    SELECT data_type INTO post_id_type
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'comments'
      AND column_name = 'post_id';

    IF post_id_type IS NOT NULL AND post_id_type <> 'text' THEN
      FOR fk_record IN
        SELECT tc.constraint_name
        FROM information_schema.table_constraints tc
        JOIN information_schema.key_column_usage kcu
          ON tc.constraint_name = kcu.constraint_name
         AND tc.table_schema = kcu.table_schema
        WHERE tc.table_schema = 'public'
          AND tc.table_name = 'comments'
          AND tc.constraint_type = 'FOREIGN KEY'
          AND kcu.column_name = 'post_id'
      LOOP
        EXECUTE format('ALTER TABLE public.comments DROP CONSTRAINT IF EXISTS %I', fk_record.constraint_name);
      END LOOP;

      ALTER TABLE public.comments
        ALTER COLUMN post_id TYPE TEXT USING post_id::text;
    END IF;

    SELECT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'comments' AND column_name = 'created_at'
    ) INTO has_created_at;

    IF has_created_at THEN
      CREATE INDEX IF NOT EXISTS idx_comments_post_id_created_at
        ON public.comments (post_id, created_at ASC);
    ELSE
      CREATE INDEX IF NOT EXISTS idx_comments_post_id
        ON public.comments (post_id);
    END IF;

    ALTER TABLE public.comments ENABLE ROW LEVEL SECURITY;

    -- CRITICAL: Always allow reading comments (fixes "0 Comments / No comments yet" under RLS)
    DROP POLICY IF EXISTS "Anyone can read comments" ON public.comments;
    CREATE POLICY "Anyone can read comments"
      ON public.comments
      FOR SELECT
      USING (true);

    DROP POLICY IF EXISTS "Authenticated users can insert own comments" ON public.comments;
    CREATE POLICY "Authenticated users can insert own comments"
      ON public.comments
      FOR INSERT
      TO authenticated
      WITH CHECK (auth.uid()::text = user_id::text);

    DROP POLICY IF EXISTS "Authenticated users can update own comments" ON public.comments;
    CREATE POLICY "Authenticated users can update own comments"
      ON public.comments
      FOR UPDATE
      TO authenticated
      USING (auth.uid()::text = user_id::text)
      WITH CHECK (auth.uid()::text = user_id::text);

    DROP POLICY IF EXISTS "Authenticated users can delete own comments" ON public.comments;
    CREATE POLICY "Authenticated users can delete own comments"
      ON public.comments
      FOR DELETE
      TO authenticated
      USING (auth.uid()::text = user_id::text);
  END IF;
END $$;


-- 4. Dedicated TEXT-safe fallback table: public.feed_comments
--    Guarantees comments on non-UUID news/Steam/Destructoid/Free Fire items
--    (and any fallback writes) always persist and load cleanly.
CREATE TABLE IF NOT EXISTS public.feed_comments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  post_id TEXT NOT NULL,
  user_id TEXT NOT NULL,
  username TEXT,
  user_avatar TEXT,
  content TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_feed_comments_post_id_created_at
  ON public.feed_comments (post_id, created_at ASC);

CREATE INDEX IF NOT EXISTS idx_feed_comments_user_id
  ON public.feed_comments (user_id);

ALTER TABLE public.feed_comments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can read feed_comments" ON public.feed_comments;
CREATE POLICY "Anyone can read feed_comments"
  ON public.feed_comments
  FOR SELECT
  USING (true);

DROP POLICY IF EXISTS "Authenticated users can insert own feed_comments" ON public.feed_comments;
CREATE POLICY "Authenticated users can insert own feed_comments"
  ON public.feed_comments
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid()::text = user_id);

DROP POLICY IF EXISTS "Authenticated users can update own feed_comments" ON public.feed_comments;
CREATE POLICY "Authenticated users can update own feed_comments"
  ON public.feed_comments
  FOR UPDATE
  TO authenticated
  USING (auth.uid()::text = user_id)
  WITH CHECK (auth.uid()::text = user_id);

DROP POLICY IF EXISTS "Authenticated users can delete own feed_comments" ON public.feed_comments;
CREATE POLICY "Authenticated users can delete own feed_comments"
  ON public.feed_comments
  FOR DELETE
  TO authenticated
  USING (auth.uid()::text = user_id);
