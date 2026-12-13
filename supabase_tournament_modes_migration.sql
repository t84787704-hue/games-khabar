-- ============================================================================
-- Gamers ID: Regular / Daily vs Weekly Reward Tournament Modes Migration
-- ============================================================================
-- 1. Adds explicit tournament mode & fee columns to public.tournaments.
-- 2. Adds an atomic SECURITY DEFINER RPC to validate and deduct 2,000 G-Coins
--    per player (8,000 G-Coins per 4-player squad) for Weekly Reward matches.
-- 3. Adds a BEFORE INSERT/UPDATE guard trigger on public.reward_claims so
--    Regular / Daily tournaments can NEVER accept reward claim submissions.
-- ============================================================================

-- 1) Add tournament mode & entry-fee columns (safe & idempotent)
ALTER TABLE public.tournaments
  ADD COLUMN IF NOT EXISTS tournament_type text NOT NULL DEFAULT 'regular',
  ADD COLUMN IF NOT EXISTS is_weekly_reward boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS entry_fee_per_player integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS entry_fee_per_team integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS reward_g_coins integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS proof_url text,
  ADD COLUMN IF NOT EXISTS proof_status text;

-- Backfill existing rows cleanly:
-- Safely parses entry_fee and prize_pool whether stored as text (e.g. 'Free', '2,000 G-Coins',
-- '1,500 PKR', ''), numeric, integer, or NULL without raising COALESCE or cast errors.
-- Only matches explicitly tagged with [WEEKLY_REWARD_1500] or paid Free Fire / PUBG
-- 1,500 PKR matches (entry_fee >= 2000 & prize_pool >= 1500) are marked weekly_reward.
WITH parsed AS (
  SELECT
    id,
    (
      coalesce(is_weekly_reward, false) = true
      OR coalesce(rules::text, '') ILIKE '%[WEEKLY_REWARD_1500]%'
      OR (
        (
          coalesce(game_name::text, '') ILIKE '%free fire%'
          OR coalesce(game_name::text, '') ILIKE '%pubg%'
          OR coalesce(game_name::text, '') ILIKE '%bgmi%'
        )
        AND coalesce(
          nullif(
            substring(replace(coalesce(entry_fee::text, ''), ',', '') FROM '[0-9]{1,9}'),
            ''
          )::integer,
          0
        ) >= 2000
        AND coalesce(
          nullif(
            substring(replace(coalesce(prize_pool::text, ''), ',', '') FROM '[0-9]{1,9}'),
            ''
          )::integer,
          0
        ) >= 1500
      )
    ) AS computed_weekly
  FROM public.tournaments
)
UPDATE public.tournaments t
SET
  tournament_type = CASE WHEN p.computed_weekly THEN 'weekly_reward' ELSE 'regular' END,
  is_weekly_reward = p.computed_weekly,
  entry_fee_per_player = CASE WHEN p.computed_weekly THEN 2000 ELSE 0 END,
  entry_fee_per_team = CASE WHEN p.computed_weekly THEN 8000 ELSE 0 END
FROM parsed p
WHERE t.id = p.id;

-- 2) Atomic 4-player squad G-Coin entry fee validation & deduction RPC
CREATE OR REPLACE FUNCTION public.deduct_weekly_tournament_entry_fees(
  p_tournament_id uuid,
  p_team_id uuid,
  p_member_ids uuid[],
  p_fee_per_player integer DEFAULT 2000,
  p_tournament_title text DEFAULT 'Weekly Reward Tournament'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid;
  v_balance bigint;
  v_shortfalls text[] := ARRAY[]::text[];
  v_display_name text;
  v_tourn_weekly boolean := false;
BEGIN
  IF p_member_ids IS NULL OR array_length(p_member_ids, 1) IS NULL OR array_length(p_member_ids, 1) < 4 THEN
    RETURN jsonb_build_object(
      'ok', false,
      'message', 'Weekly Reward Tournaments require a full 4-player squad (8,000 G-Coins total = 2,000 G-Coins per player).'
    );
  END IF;

  SELECT coalesce(is_weekly_reward, false)
    INTO v_tourn_weekly
    FROM public.tournaments
   WHERE id = p_tournament_id;

  IF NOT coalesce(v_tourn_weekly, false) THEN
    RETURN jsonb_build_object(
      'ok', true,
      'deducted_member_ids', to_jsonb(ARRAY[]::uuid[]),
      'message', 'Regular / Daily tournament has Free Entry (0 G-Coins).'
    );
  END IF;

  -- Lock & verify all 4 squad members' balances before deducting any coins
  FOREACH v_uid IN ARRAY p_member_ids[1:4] LOOP
    SELECT coalesce(
      (SELECT cw.g_coins::bigint FROM public.coin_wallets cw WHERE cw.user_id = v_uid FOR UPDATE),
      (SELECT u.g_coins::bigint FROM public.users u WHERE u.id = v_uid),
      0::bigint
    ) INTO v_balance;

    IF coalesce(v_balance, 0) < p_fee_per_player THEN
      SELECT coalesce(nullif(trim(u.username), ''), nullif(trim(u.display_name), ''), left(v_uid::text, 8))
        INTO v_display_name
        FROM public.users u
       WHERE u.id = v_uid;

      v_shortfalls := array_append(
        v_shortfalls,
        format('%s (has %s / needs %s G-Coins)', coalesce(v_display_name, left(v_uid::text, 8)), coalesce(v_balance, 0), p_fee_per_player)
      );
    END IF;
  END LOOP;

  IF array_length(v_shortfalls, 1) IS NOT NULL AND array_length(v_shortfalls, 1) > 0 THEN
    RETURN jsonb_build_object(
      'ok', false,
      'message', format(
        'Insufficient G-Coins! Every player in your 4-player squad needs %s G-Coins (8,000 G-Coins/team). Shortfall: %s',
        p_fee_per_player,
        array_to_string(v_shortfalls, ', ')
      )
    );
  END IF;

  -- Deduct p_fee_per_player from each of the 4 players atomically
  FOREACH v_uid IN ARRAY p_member_ids[1:4] LOOP
    UPDATE public.coin_wallets
       SET g_coins = greatest(0, coalesce(g_coins, 0) - p_fee_per_player),
           updated_at = now()
     WHERE user_id = v_uid;

    UPDATE public.users
       SET g_coins = greatest(0, coalesce(g_coins, 0) - p_fee_per_player)
     WHERE id = v_uid;

    BEGIN
      INSERT INTO public.coin_transactions (
        user_id, amount, type, title, description, room_id, created_at
      ) VALUES (
        v_uid,
        -p_fee_per_player,
        'tournament_entry',
        'Weekly Reward Tournament Entry',
        format('Entry fee (-%s G-Coins) for Weekly Reward Tournament "%s" (Team %s)', p_fee_per_player, p_tournament_title, p_team_id),
        p_tournament_id::text,
        now()
      );
    EXCEPTION WHEN OTHERS THEN
      -- Ignore optional audit log insert issues if schema differs
      NULL;
    END;
  END LOOP;

  RETURN jsonb_build_object(
    'ok', true,
    'deducted_member_ids', to_jsonb(p_member_ids[1:4]),
    'message', format('Deducted %s G-Coins per player (8,000 G-Coins total).', p_fee_per_player)
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.deduct_weekly_tournament_entry_fees(uuid, uuid, uuid[], integer, text) TO authenticated;

-- 3) Backend guard: block any reward_claims submission for tournaments where
--    rewards are NOT enabled (Regular / Daily) OR where Win Proof has NOT been uploaded.
CREATE OR REPLACE FUNCTION public.guard_regular_tournament_reward_claims()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_week_key text := lower(trim(coalesce(NEW.week_key::text, '')));
  v_status text := lower(trim(coalesce(NEW.status::text, '')));
  v_player_uid text := upper(trim(coalesce(NEW.player_uid::text, '')));
  v_raw_id text;
  v_tourn_uuid uuid;
  v_is_weekly boolean;
  v_proof_url text;
  v_proof_status text;
  v_has_proof_row boolean := false;
BEGIN
  -- Always allow Win Proof upload rows themselves (`tourn_proof_<id>` / `WIN_PROOF` / `PROOF_SUBMISSION`)
  IF v_week_key LIKE 'tourn_proof_%'
     OR v_status IN ('proof_pending', 'proof_approved', 'proof_rejected')
     OR v_player_uid IN ('WIN_PROOF', 'PROOF_SUBMISSION')
     OR upper(trim(coalesce(NEW.admin_note::text, ''))) LIKE 'WIN_PROOF|%' THEN
    RETURN NEW;
  END IF;

  -- Enforce rules on every tournament-linked reward claim (`tourn_<tournament_uuid>...`)
  IF v_week_key LIKE 'tourn_%' THEN
    v_raw_id := substring(v_week_key FROM '^tourn_([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})');
    IF v_raw_id IS NULL THEN
      RAISE EXCEPTION 'Invalid tournament reward claim key. Only admin-enabled Reward Tournaments with uploaded Win Proof qualify.'
        USING ERRCODE = 'P0001';
    END IF;

    v_tourn_uuid := v_raw_id::uuid;
    SELECT coalesce(t.is_weekly_reward, false),
           trim(coalesce(t.proof_url::text, '')),
           lower(trim(coalesce(t.proof_status::text, '')))
      INTO v_is_weekly, v_proof_url, v_proof_status
      FROM public.tournaments t
     WHERE t.id = v_tourn_uuid;

    IF NOT FOUND OR NOT coalesce(v_is_weekly, false) THEN
      RAISE EXCEPTION 'Reward claims are disabled for Regular / Daily tournaments. Only admin-enabled Reward Tournaments support redeemable rewards.'
        USING ERRCODE = 'P0001';
    END IF;

    IF v_proof_status = 'rejected' THEN
      RAISE EXCEPTION 'Win Proof for this Reward Tournament was rejected. Upload a valid Win Proof before claiming.'
        USING ERRCODE = 'P0001';
    END IF;

    IF v_proof_url = '' AND v_proof_status NOT IN ('under_review', 'pending', 'approved', 'accepted') THEN
      SELECT EXISTS (
        SELECT 1
          FROM public.reward_claims rc
         WHERE lower(trim(coalesce(rc.week_key::text, ''))) = 'tourn_proof_' || v_raw_id
           AND lower(trim(coalesce(rc.status::text, ''))) NOT IN ('rejected', 'deleted')
           AND (
             trim(coalesce(to_jsonb(rc)->>'proof_image_url', '')) <> ''
             OR upper(trim(coalesce(rc.admin_note::text, ''))) LIKE 'WIN_PROOF|%'
           )
      ) INTO v_has_proof_row;

      IF NOT v_has_proof_row THEN
        RAISE EXCEPTION 'Win Proof has not been uploaded for this Reward Tournament. Upload Win Proof first to unlock reward claiming.'
          USING ERRCODE = 'P0001';
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_regular_tournament_reward_claims ON public.reward_claims;
CREATE TRIGGER trg_guard_regular_tournament_reward_claims
  BEFORE INSERT OR UPDATE ON public.reward_claims
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_regular_tournament_reward_claims();
