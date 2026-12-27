-- ============================================================================
-- Games Khabar: Optional Per-Tournament Ad-Gate for Free Tournaments
-- Safe, idempotent migration (NO ALTER DATABASE statements).
-- ============================================================================

-- 1. Add optional required_ads_to_join column to public.tournaments (default 0 = disabled)
ALTER TABLE public.tournaments
  ADD COLUMN IF NOT EXISTS required_ads_to_join integer NOT NULL DEFAULT 0;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conname = 'tournaments_required_ads_to_join_range_chk'
  ) THEN
    ALTER TABLE public.tournaments
      ADD CONSTRAINT tournaments_required_ads_to_join_range_chk
      CHECK (required_ads_to_join >= 0 AND required_ads_to_join <= 10);
  END IF;
END $$;

-- 2. Track per-user completed ads for each ad-gated Free tournament
CREATE TABLE IF NOT EXISTS public.tournament_ad_gate_progress (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tournament_id text NOT NULL,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  ads_watched integer NOT NULL DEFAULT 0 CHECK (ads_watched >= 0 AND ads_watched <= 20),
  required_ads integer NOT NULL DEFAULT 0 CHECK (required_ads >= 0 AND required_ads <= 10),
  last_ad_network text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT tournament_ad_gate_progress_unique_user UNIQUE (tournament_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_tournament_ad_gate_progress_user
  ON public.tournament_ad_gate_progress (user_id, tournament_id);

-- 3. Enable Row Level Security (strict user ownership + admin read access)
ALTER TABLE public.tournament_ad_gate_progress ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own tournament ad gate progress"
  ON public.tournament_ad_gate_progress;
CREATE POLICY "Users can view own tournament ad gate progress"
  ON public.tournament_ad_gate_progress
  FOR SELECT
  TO authenticated
  USING (
    auth.uid() = user_id
    OR EXISTS (
      SELECT 1
      FROM public.users u
      WHERE u.id = auth.uid()
        AND (
          lower(coalesce(u.role, '')) IN ('admin', 'super_admin', 'owner')
          OR coalesce(u.is_admin, false) = true
        )
    )
  );

DROP POLICY IF EXISTS "Users can insert own tournament ad gate progress"
  ON public.tournament_ad_gate_progress;
CREATE POLICY "Users can insert own tournament ad gate progress"
  ON public.tournament_ad_gate_progress
  FOR INSERT
  TO authenticated
  WITH CHECK (
    auth.uid() = user_id
    AND ads_watched >= 0
    AND ads_watched <= 20
  );

DROP POLICY IF EXISTS "Users can update own tournament ad gate progress"
  ON public.tournament_ad_gate_progress;
CREATE POLICY "Users can update own tournament ad gate progress"
  ON public.tournament_ad_gate_progress
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (
    auth.uid() = user_id
    AND ads_watched >= 0
    AND ads_watched <= 20
  );

-- 4. Atomic helper RPC to record a verified ad completion server-side (caller = auth.uid())
CREATE OR REPLACE FUNCTION public.record_tournament_ad_gate_completion(
  p_tournament_id text,
  p_required_ads integer,
  p_ad_network text DEFAULT NULL
)
RETURNS TABLE (
  ads_watched integer,
  required_ads integer,
  unlocked boolean
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_req integer := LEAST(GREATEST(COALESCE(p_required_ads, 0), 0), 10);
  v_new_count integer := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF p_tournament_id IS NULL OR length(trim(p_tournament_id)) = 0 THEN
    RAISE EXCEPTION 'Invalid tournament_id';
  END IF;

  INSERT INTO public.tournament_ad_gate_progress (
    tournament_id,
    user_id,
    ads_watched,
    required_ads,
    last_ad_network,
    updated_at
  )
  VALUES (
    trim(p_tournament_id),
    v_uid,
    1,
    v_req,
    left(coalesce(p_ad_network, ''), 64),
    now()
  )
  ON CONFLICT (tournament_id, user_id)
  DO UPDATE SET
    ads_watched = LEAST(public.tournament_ad_gate_progress.ads_watched + 1, GREATEST(v_req, public.tournament_ad_gate_progress.ads_watched + 1), 20),
    required_ads = GREATEST(public.tournament_ad_gate_progress.required_ads, v_req),
    last_ad_network = COALESCE(NULLIF(left(coalesce(p_ad_network, ''), 64), ''), public.tournament_ad_gate_progress.last_ad_network),
    updated_at = now()
  RETURNING public.tournament_ad_gate_progress.ads_watched INTO v_new_count;

  RETURN QUERY
  SELECT
    v_new_count,
    v_req,
    (v_req <= 0 OR v_new_count >= v_req);
END;
$$;

REVOKE ALL ON FUNCTION public.record_tournament_ad_gate_completion(text, integer, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.record_tournament_ad_gate_completion(text, integer, text) TO authenticated;
