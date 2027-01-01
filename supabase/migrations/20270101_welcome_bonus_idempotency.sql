-- ===============================================================================
-- Strictly Once-Per-User 1,000 G-Coins Welcome Bonus & Notification Idempotency
-- Migration: 20270101_welcome_bonus_idempotency.sql
--
-- Scope:
--   - Ensures public.users has welcome_bonus_claimed & welcome_bonus_claimed_at.
--   - Creates public.welcome_bonus_claims (user_id uuid PRIMARY KEY) as an atomic
--     DB-level idempotency ledger that applies safely even if historical duplicate
--     rows already exist in coin_transactions or notifications.
--   - Backfills existing claimed users from users, coin_transactions, and notifications.
--   - Adds BEFORE INSERT duplicate-skip guards on coin_transactions and notifications
--     for type = 'welcome_bonus' so retries / legacy clients cannot double-insert.
--   - Provides atomic SECURITY DEFINER RPC: public.claim_welcome_bonus_once(uuid).
--   - Does NOT touch referral logic or public.admin_payment_accounts.
-- ===============================================================================

-- 1. Ensure flag columns exist on public.users
ALTER TABLE public.users
  ADD COLUMN IF NOT EXISTS welcome_bonus_claimed boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS welcome_bonus_claimed_at timestamptz;

-- 2. Dedicated atomic once-per-user ledger table (PK enforces strict 1 claim/user)
CREATE TABLE IF NOT EXISTS public.welcome_bonus_claims (
  user_id uuid PRIMARY KEY,
  amount integer NOT NULL DEFAULT 1000,
  claimed_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.welcome_bonus_claims ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'welcome_bonus_claims'
      AND policyname = 'welcome_bonus_claims_select_own'
  ) THEN
    CREATE POLICY welcome_bonus_claims_select_own
      ON public.welcome_bonus_claims
      FOR SELECT
      TO authenticated
      USING (auth.uid() = user_id);
  END IF;
END $$;

-- 3. Backfill historical claims safely (handles uuid/text user_id variants & existing duplicates)
INSERT INTO public.welcome_bonus_claims (user_id, amount, claimed_at)
SELECT u.id, 1000, coalesce(u.welcome_bonus_claimed_at, u.created_at, now())
FROM public.users u
WHERE u.welcome_bonus_claimed = true
ON CONFLICT (user_id) DO NOTHING;

DO $$
BEGIN
  IF to_regclass('public.coin_transactions') IS NOT NULL THEN
    INSERT INTO public.welcome_bonus_claims (user_id, amount, claimed_at)
    SELECT
      (tx.user_id::text)::uuid,
      1000,
      min(coalesce(tx.created_at, now()))
    FROM public.coin_transactions tx
    WHERE lower(coalesce(tx.type::text, '')) = 'welcome_bonus'
      AND tx.user_id::text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    GROUP BY (tx.user_id::text)::uuid
    ON CONFLICT (user_id) DO NOTHING;
  END IF;
END $$;

DO $$
BEGIN
  IF to_regclass('public.notifications') IS NOT NULL THEN
    INSERT INTO public.welcome_bonus_claims (user_id, amount, claimed_at)
    SELECT
      (n.user_id::text)::uuid,
      1000,
      min(coalesce(n.created_at, now()))
    FROM public.notifications n
    WHERE (
      lower(coalesce(n.type::text, '')) = 'welcome_bonus'
      OR lower(coalesce(n.title::text, '')) = 'welcome to gamers id!'
    )
      AND n.user_id::text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    GROUP BY (n.user_id::text)::uuid
    ON CONFLICT (user_id) DO NOTHING;
  END IF;
END $$;

-- Sync public.users.welcome_bonus_claimed from the backfilled ledger
UPDATE public.users u
SET welcome_bonus_claimed = true,
    welcome_bonus_claimed_at = coalesce(u.welcome_bonus_claimed_at, c.claimed_at, now())
FROM public.welcome_bonus_claims c
WHERE u.id = c.user_id
  AND u.welcome_bonus_claimed IS DISTINCT FROM true;

-- 4. DB-level BEFORE INSERT guard triggers to prevent any future duplicate welcome_bonus rows
CREATE OR REPLACE FUNCTION public.prevent_duplicate_welcome_bonus_tx()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF lower(coalesce(NEW.type::text, '')) = 'welcome_bonus' THEN
    IF EXISTS (
      SELECT 1
      FROM public.coin_transactions tx
      WHERE tx.user_id::text = NEW.user_id::text
        AND lower(coalesce(tx.type::text, '')) = 'welcome_bonus'
    ) THEN
      RETURN NULL;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.coin_transactions') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_prevent_duplicate_welcome_bonus_tx ON public.coin_transactions;
    CREATE TRIGGER trg_prevent_duplicate_welcome_bonus_tx
      BEFORE INSERT ON public.coin_transactions
      FOR EACH ROW
      EXECUTE FUNCTION public.prevent_duplicate_welcome_bonus_tx();
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.prevent_duplicate_welcome_bonus_notif()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF lower(coalesce(NEW.type::text, '')) = 'welcome_bonus'
     OR lower(coalesce(NEW.title::text, '')) = 'welcome to gamers id!' THEN
    IF EXISTS (
      SELECT 1
      FROM public.notifications n
      WHERE n.user_id::text = NEW.user_id::text
        AND (
          lower(coalesce(n.type::text, '')) = 'welcome_bonus'
          OR lower(coalesce(n.title::text, '')) = 'welcome to gamers id!'
        )
    ) THEN
      RETURN NULL;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.notifications') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_prevent_duplicate_welcome_bonus_notif ON public.notifications;
    CREATE TRIGGER trg_prevent_duplicate_welcome_bonus_notif
      BEFORE INSERT ON public.notifications
      FOR EACH ROW
      EXECUTE FUNCTION public.prevent_duplicate_welcome_bonus_notif();
  END IF;
END $$;

-- 5. Atomic SECURITY DEFINER RPC: strictly once-per-user 1,000 G-Coins welcome bonus + notification
CREATE OR REPLACE FUNCTION public.claim_welcome_bonus_once(
  p_user_id uuid DEFAULT auth.uid()
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_auth_uid uuid := auth.uid();
  v_uid uuid := coalesce(v_auth_uid, p_user_id);
  v_bonus integer := 1000;
  v_inserted_uid uuid;
  v_already_exists boolean := false;
  v_balance_after integer := 0;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object(
      'claimed', false,
      'already_claimed', false,
      'amount', 0,
      'reason', 'unauthenticated'
    );
  END IF;

  -- Prevent one authenticated user from claiming on behalf of another user
  IF v_auth_uid IS NOT NULL AND p_user_id IS NOT NULL AND p_user_id <> v_auth_uid THEN
    RETURN jsonb_build_object(
      'claimed', false,
      'already_claimed', false,
      'amount', 0,
      'reason', 'forbidden'
    );
  END IF;

  -- Serialize concurrent login / profile-save calls for the same user
  PERFORM pg_advisory_xact_lock(hashtext('welcome_bonus:' || v_uid::text));

  -- Check all historical sources before claiming
  SELECT EXISTS (
    SELECT 1 FROM public.welcome_bonus_claims WHERE user_id = v_uid
  ) INTO v_already_exists;

  IF NOT v_already_exists THEN
    SELECT EXISTS (
      SELECT 1 FROM public.users
      WHERE id = v_uid AND welcome_bonus_claimed = true
    ) INTO v_already_exists;
  END IF;

  IF NOT v_already_exists AND to_regclass('public.coin_transactions') IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1 FROM public.coin_transactions
      WHERE user_id::text = v_uid::text
        AND lower(coalesce(type::text, '')) = 'welcome_bonus'
    ) INTO v_already_exists;
  END IF;

  IF NOT v_already_exists AND to_regclass('public.notifications') IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1 FROM public.notifications
      WHERE user_id::text = v_uid::text
        AND (
          lower(coalesce(type::text, '')) = 'welcome_bonus'
          OR lower(coalesce(title::text, '')) = 'welcome to gamers id!'
        )
    ) INTO v_already_exists;
  END IF;

  IF v_already_exists THEN
    INSERT INTO public.welcome_bonus_claims (user_id, amount, claimed_at)
    VALUES (v_uid, v_bonus, now())
    ON CONFLICT (user_id) DO NOTHING;

    UPDATE public.users
    SET welcome_bonus_claimed = true,
        welcome_bonus_claimed_at = coalesce(welcome_bonus_claimed_at, now())
    WHERE id = v_uid;

    RETURN jsonb_build_object(
      'claimed', false,
      'already_claimed', true,
      'amount', 0
    );
  END IF;

  -- Atomic primary-key claim
  INSERT INTO public.welcome_bonus_claims (user_id, amount, claimed_at)
  VALUES (v_uid, v_bonus, now())
  ON CONFLICT (user_id) DO NOTHING
  RETURNING user_id INTO v_inserted_uid;

  IF v_inserted_uid IS NULL THEN
    UPDATE public.users
    SET welcome_bonus_claimed = true,
        welcome_bonus_claimed_at = coalesce(welcome_bonus_claimed_at, now())
    WHERE id = v_uid;

    RETURN jsonb_build_object(
      'claimed', false,
      'already_claimed', true,
      'amount', 0
    );
  END IF;

  -- Credit wallet atomically (supports both coin_wallets and users.coins/g_coins)
  BEGIN
    INSERT INTO public.coin_wallets (user_id, g_coins, updated_at)
    VALUES (v_uid, v_bonus, now())
    ON CONFLICT (user_id) DO UPDATE
      SET g_coins = coalesce(public.coin_wallets.g_coins, 0) + v_bonus,
          updated_at = now()
    RETURNING g_coins INTO v_balance_after;
  EXCEPTION WHEN OTHERS THEN
    v_balance_after := 0;
  END;

  BEGIN
    UPDATE public.users
    SET coins = coalesce(coins, 0) + v_bonus,
        welcome_bonus_claimed = true,
        welcome_bonus_claimed_at = now(),
        updated_at = now()
    WHERE id = v_uid
    RETURNING coalesce(coins, v_balance_after) INTO v_balance_after;
  EXCEPTION WHEN undefined_column OR undefined_table THEN
    UPDATE public.users
    SET welcome_bonus_claimed = true,
        welcome_bonus_claimed_at = now()
    WHERE id = v_uid;
  END;

  BEGIN
    UPDATE public.users
    SET g_coins = coalesce(g_coins, 0) + v_bonus
    WHERE id = v_uid;
  EXCEPTION WHEN undefined_column OR undefined_table THEN
    NULL;
  END;

  -- Record single audit transaction
  BEGIN
    INSERT INTO public.coin_transactions (
      user_id, amount, type, title, description, status, balance_after, created_at
    ) VALUES (
      v_uid,
      v_bonus,
      'welcome_bonus',
      'Welcome Bonus',
      'First time signup bonus',
      'completed',
      nullif(v_balance_after, 0),
      now()
    );
  EXCEPTION WHEN OTHERS THEN
    BEGIN
      INSERT INTO public.coin_transactions (
        user_id, amount, type, description, balance_after, created_at
      ) VALUES (
        v_uid::text,
        v_bonus,
        'welcome_bonus',
        'Welcome Bonus - First time signup bonus',
        nullif(v_balance_after, 0),
        now()
      );
    EXCEPTION WHEN OTHERS THEN
      INSERT INTO public.coin_transactions (
        user_id, amount, type, description, created_at
      ) VALUES (
        v_uid::text,
        v_bonus,
        'welcome_bonus',
        'Welcome Bonus - First time signup bonus',
        now()
      );
    END;
  END;

  -- Record single welcome notification
  BEGIN
    INSERT INTO public.notifications (
      user_id, title, body, type, is_read, created_at
    ) VALUES (
      v_uid,
      'Welcome to Gamers ID!',
      'Welcome to Gamers ID! Aapko 1000 G-Coins mile hain!',
      'welcome_bonus',
      false,
      now()
    );
  EXCEPTION WHEN OTHERS THEN
    BEGIN
      INSERT INTO public.notifications (
        user_id, title, message, type, is_read, created_at
      ) VALUES (
        v_uid,
        'Welcome to Gamers ID!',
        'Welcome to Gamers ID! Aapko 1000 G-Coins mile hain!',
        'welcome_bonus',
        false,
        now()
      );
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END;

  RETURN jsonb_build_object(
    'claimed', true,
    'already_claimed', false,
    'amount', v_bonus,
    'balance_after', v_balance_after
  );
END;
$$;

REVOKE ALL ON FUNCTION public.claim_welcome_bonus_once(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.claim_welcome_bonus_once(uuid) TO authenticated;
