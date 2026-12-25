-- ============================================================================
-- Gamers ID: Server-Side Device-Gated Referral Bonus RPC
-- File: supabase/migrations/20261225_claim_referral_bonus_rpc.sql
--
-- Requirements & Guarantees:
-- - Does NOT alter `public.referral_device_claims` schema or its existing
--   SELECT-only owner RLS policies.
-- - SECURITY DEFINER with fixed `SET search_path = public`.
-- - Uses `auth.uid()` as the referred user; rejects unauthenticated callers.
-- - Resolves referrer from `public.profiles` (with `public.users` fallback),
--   blocking self-referrals and duplicate referrals per `referred_user_id`.
-- - Enforces one-claim-per-device via `public.referral_device_claims.device_hash`
--   atomically (safe under concurrent requests).
-- - Credits 200 G-Coins server-side only (no client balance mutation) and logs
--   audit entries into `public.coin_transactions`.
-- - Grants EXECUTE exclusively to `authenticated`.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.claim_referral_bonus(
  p_referrer_code text,
  p_device_hash text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_referred_uid uuid := auth.uid();
  v_code_clean text;
  v_code_upper text;
  v_code_lower text;
  v_device_hash text;

  v_referrer_uid uuid;
  v_referrer_name text := 'Gamer';
  v_referred_name text := 'New Gamer';
  v_canonical_code text;
  v_reference_id text;

  v_existing_device_claim_id uuid;
  v_existing_referred_claim boolean := false;
  v_existing_referred_by text;
  v_inserted_claim_id uuid;

  v_bonus_coins integer := 200;
  v_referred_balance_after bigint := 0;
  v_referrer_balance_after bigint := 0;
BEGIN
  -- 1. Strict authentication check
  IF v_referred_uid IS NULL THEN
    RETURN jsonb_build_object(
      'ok', false,
      'status', 'unauthenticated',
      'coins_awarded', 0,
      'message', 'Authentication required to claim a referral bonus.'
    );
  END IF;

  -- 2. Validate inputs
  v_code_clean := trim(coalesce(p_referrer_code, ''));
  v_code_clean := regexp_replace(v_code_clean, '^@+', '');
  v_code_upper := upper(v_code_clean);
  v_code_lower := lower(v_code_clean);

  v_device_hash := lower(trim(coalesce(p_device_hash, '')));

  IF v_code_clean = '' THEN
    RETURN jsonb_build_object(
      'ok', false,
      'status', 'invalid_referral_code',
      'coins_awarded', 0,
      'message', 'Please enter a valid referral code.'
    );
  END IF;

  -- Expect a SHA-256 hex digest (or non-empty normalized hash >= 16 chars)
  IF length(v_device_hash) < 16 OR v_device_hash !~ '^[a-f0-9_-]+$' THEN
    RETURN jsonb_build_object(
      'ok', false,
      'status', 'invalid_device_hash',
      'coins_awarded', 0,
      'message', 'Device verification failed. Please restart the app and try again.'
    );
  END IF;

  -- 3. Check if this device already claimed a referral bonus
  SELECT rdc.id
    INTO v_existing_device_claim_id
    FROM public.referral_device_claims rdc
   WHERE rdc.device_hash = v_device_hash
   LIMIT 1;

  IF v_existing_device_claim_id IS NOT NULL THEN
    -- Audit blocked duplicate device attempt without crediting any coins
    BEGIN
      INSERT INTO public.coin_transactions (
        user_id, amount, type, description, reference_id, created_at
      ) VALUES (
        v_referred_uid::text,
        0,
        'referral_blocked',
        format('blocked_duplicate_device (code=%s)', left(v_code_upper, 32)),
        'blocked_device_' || left(v_device_hash, 24),
        now()
      );
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;

    RETURN jsonb_build_object(
      'ok', false,
      'status', 'already_claimed_on_device',
      'blocked_status', 'blocked_duplicate_device',
      'coins_awarded', 0,
      'message', 'Is device par pehle hi referral/account claim ho chuka hai.'
    );
  END IF;

  -- 4. Block duplicate referrals for the same referred_user_id
  SELECT EXISTS (
    SELECT 1
      FROM public.referral_device_claims rdc
     WHERE rdc.referred_user_id::text = v_referred_uid::text
  ) INTO v_existing_referred_claim;

  IF v_existing_referred_claim THEN
    RETURN jsonb_build_object(
      'ok', false,
      'status', 'already_referred',
      'coins_awarded', 0,
      'message', 'You have already claimed a referral bonus on this account.'
    );
  END IF;

  BEGIN
    SELECT nullif(trim(coalesce(u.referred_by, '')), '')
      INTO v_existing_referred_by
      FROM public.users u
     WHERE u.id = v_referred_uid OR u.uid = v_referred_uid::text
     LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    v_existing_referred_by := NULL;
  END;

  IF v_existing_referred_by IS NOT NULL AND lower(v_existing_referred_by) <> 'null' THEN
    RETURN jsonb_build_object(
      'ok', false,
      'status', 'already_referred',
      'coins_awarded', 0,
      'message', 'You have already linked a referral code on this account.'
    );
  END IF;

  BEGIN
    IF EXISTS (
      SELECT 1
        FROM public.referrals r
       WHERE r.referred_id::text = v_referred_uid::text
    ) THEN
      RETURN jsonb_build_object(
        'ok', false,
        'status', 'already_referred',
        'coins_awarded', 0,
        'message', 'You have already linked a referral code on this account.'
      );
    END IF;
  EXCEPTION WHEN undefined_table THEN
    NULL;
  END;

  -- 5. Resolve referrer profile by referral code (profiles first, users fallback)
  --    Uses to_jsonb(...) for optional columns so missing columns never error.
  BEGIN
    SELECT
      p.id,
      coalesce(
        nullif(trim(coalesce(to_jsonb(p)->>'display_name', '')), ''),
        nullif(trim(coalesce(to_jsonb(p)->>'full_name', '')), ''),
        nullif(trim(coalesce(to_jsonb(p)->>'username', '')), ''),
        'Gamer'
      )
      INTO v_referrer_uid, v_referrer_name
      FROM public.profiles p
     WHERE upper(coalesce(to_jsonb(p)->>'referral_code', '')) = v_code_upper
        OR lower(coalesce(to_jsonb(p)->>'username', '')) = v_code_lower
        OR p.id::text = v_code_clean
        OR ('GK' || upper(left(regexp_replace(p.id::text, '[^a-zA-Z0-9]', '', 'g'), 6))) = v_code_upper
     LIMIT 1;
  EXCEPTION WHEN undefined_table THEN
    v_referrer_uid := NULL;
  END;

  IF v_referrer_uid IS NULL THEN
    BEGIN
      SELECT
        u.id,
        coalesce(
          nullif(trim(coalesce(to_jsonb(u)->>'display_name', '')), ''),
          nullif(trim(coalesce(to_jsonb(u)->>'username', '')), ''),
          'Gamer'
        )
        INTO v_referrer_uid, v_referrer_name
        FROM public.users u
       WHERE upper(coalesce(to_jsonb(u)->>'referral_code', '')) = v_code_upper
          OR lower(coalesce(to_jsonb(u)->>'username', '')) = v_code_lower
          OR u.id::text = v_code_clean
          OR coalesce(to_jsonb(u)->>'uid', '') = v_code_clean
          OR ('GK' || upper(left(regexp_replace(u.id::text, '[^a-zA-Z0-9]', '', 'g'), 6))) = v_code_upper
          OR (
            coalesce(to_jsonb(u)->>'uid', '') <> ''
            AND ('GK' || upper(left(regexp_replace(coalesce(to_jsonb(u)->>'uid', ''), '[^a-zA-Z0-9]', '', 'g'), 6))) = v_code_upper
          )
       LIMIT 1;
    EXCEPTION WHEN undefined_table THEN
      v_referrer_uid := NULL;
    END;
  END IF;

  IF v_referrer_uid IS NULL THEN
    RETURN jsonb_build_object(
      'ok', false,
      'status', 'invalid_referral_code',
      'coins_awarded', 0,
      'message', 'Invalid referral code. Please check the code and try again.'
    );
  END IF;

  -- 6. Block self-referrals
  IF v_referrer_uid = v_referred_uid THEN
    RETURN jsonb_build_object(
      'ok', false,
      'status', 'self_referral_blocked',
      'coins_awarded', 0,
      'message', 'You cannot use your own referral code.'
    );
  END IF;

  -- Resolve referred user's display name for records & audit logs
  BEGIN
    SELECT coalesce(
      nullif(trim(coalesce(to_jsonb(u)->>'display_name', '')), ''),
      nullif(trim(coalesce(to_jsonb(u)->>'username', '')), ''),
      'New Gamer'
    )
      INTO v_referred_name
      FROM public.users u
     WHERE u.id = v_referred_uid OR u.uid = v_referred_uid::text
     LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    v_referred_name := 'New Gamer';
  END;
  v_referred_name := coalesce(nullif(trim(v_referred_name), ''), 'New Gamer');

  v_canonical_code :=
    'GK' || upper(left(regexp_replace(v_referrer_uid::text, '[^a-zA-Z0-9]', '', 'g'), 6));
  v_reference_id := format('referral_%s_%s', v_referrer_uid::text, v_referred_uid::text);

  -- 7. Atomically claim device lock in `public.referral_device_claims`
  --    ON CONFLICT guarantees concurrent requests from the same device cannot race.
  INSERT INTO public.referral_device_claims (
    device_hash,
    referred_user_id,
    referrer_user_id,
    status
  ) VALUES (
    v_device_hash,
    v_referred_uid,
    v_referrer_uid,
    'credited'
  )
  ON CONFLICT (device_hash) DO NOTHING
  RETURNING id INTO v_inserted_claim_id;

  IF v_inserted_claim_id IS NULL THEN
    RETURN jsonb_build_object(
      'ok', false,
      'status', 'already_claimed_on_device',
      'blocked_status', 'blocked_duplicate_device',
      'coins_awarded', 0,
      'message', 'Is device par pehle hi referral/account claim ho chuka hai.'
    );
  END IF;

  -- 8. Persist referred_by on `public.users` & record in `public.referrals`
  BEGIN
    UPDATE public.users
       SET referred_by = v_referrer_uid::text,
           updated_at = now()
     WHERE id = v_referred_uid OR uid = v_referred_uid::text;
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;

  BEGIN
    INSERT INTO public.referrals (
      referrer_id,
      referred_id,
      referrer_name,
      referred_name,
      referral_code,
      reward_coins,
      status,
      created_at
    ) VALUES (
      v_referrer_uid::text,
      v_referred_uid::text,
      v_referrer_name,
      v_referred_name,
      v_canonical_code,
      v_bonus_coins,
      'completed',
      now()
    )
    ON CONFLICT DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;

  -- 9. Credit +200 G-Coins atomically on the server to BOTH referred user and referrer
  --    Sync `public.coin_wallets` and `public.users` safely across schema variants.
  -- 9a. Referred user wallet credit
  BEGIN
    INSERT INTO public.coin_wallets (user_id, g_coins, updated_at)
    VALUES (v_referred_uid, v_bonus_coins, now())
    ON CONFLICT (user_id) DO UPDATE
      SET g_coins = coalesce(public.coin_wallets.g_coins, 0) + v_bonus_coins,
          updated_at = now()
    RETURNING g_coins INTO v_referred_balance_after;
  EXCEPTION WHEN OTHERS THEN
    v_referred_balance_after := 0;
  END;

  BEGIN
    UPDATE public.users
       SET coins = coalesce(coins, 0) + v_bonus_coins,
           updated_at = now()
     WHERE id = v_referred_uid OR uid = v_referred_uid::text
     RETURNING coins INTO v_referred_balance_after;
  EXCEPTION WHEN undefined_column OR undefined_table THEN
    NULL;
  END;

  BEGIN
    UPDATE public.users
       SET g_coins = coalesce(g_coins, 0) + v_bonus_coins
     WHERE id = v_referred_uid OR uid = v_referred_uid::text;
  EXCEPTION WHEN undefined_column OR undefined_table THEN
    NULL;
  END;

  -- 9b. Referrer wallet credit
  BEGIN
    INSERT INTO public.coin_wallets (user_id, g_coins, updated_at)
    VALUES (v_referrer_uid, v_bonus_coins, now())
    ON CONFLICT (user_id) DO UPDATE
      SET g_coins = coalesce(public.coin_wallets.g_coins, 0) + v_bonus_coins,
          updated_at = now()
    RETURNING g_coins INTO v_referrer_balance_after;
  EXCEPTION WHEN OTHERS THEN
    v_referrer_balance_after := 0;
  END;

  BEGIN
    UPDATE public.users
       SET coins = coalesce(coins, 0) + v_bonus_coins,
           updated_at = now()
     WHERE id = v_referrer_uid OR uid = v_referrer_uid::text
     RETURNING coins INTO v_referrer_balance_after;
  EXCEPTION WHEN undefined_column OR undefined_table THEN
    NULL;
  END;

  BEGIN
    UPDATE public.users
       SET g_coins = coalesce(g_coins, 0) + v_bonus_coins
     WHERE id = v_referrer_uid OR uid = v_referrer_uid::text;
  EXCEPTION WHEN undefined_column OR undefined_table THEN
    NULL;
  END;

  -- 10. Record audit entries in `public.coin_transactions`
  BEGIN
    INSERT INTO public.coin_transactions (
      user_id, amount, type, description, balance_after, reference_id, created_at
    ) VALUES (
      v_referred_uid::text,
      v_bonus_coins,
      'referral',
      format('Referral bonus (+%s G-Coins) via %s', v_bonus_coins, v_referrer_name),
      nullif(v_referred_balance_after, 0),
      v_reference_id,
      now()
    );
  EXCEPTION WHEN OTHERS THEN
    BEGIN
      INSERT INTO public.coin_transactions (
        user_id, amount, type, description, created_at
      ) VALUES (
        v_referred_uid::text,
        v_bonus_coins,
        'referral',
        format('Referral bonus (+%s G-Coins) via %s', v_bonus_coins, v_referrer_name),
        now()
      );
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END;

  BEGIN
    INSERT INTO public.coin_transactions (
      user_id, amount, type, description, balance_after, reference_id, created_at
    ) VALUES (
      v_referrer_uid::text,
      v_bonus_coins,
      'referral',
      format('Referral bonus (+%s G-Coins) for inviting %s', v_bonus_coins, v_referred_name),
      nullif(v_referrer_balance_after, 0),
      v_reference_id,
      now()
    );
  EXCEPTION WHEN OTHERS THEN
    BEGIN
      INSERT INTO public.coin_transactions (
        user_id, amount, type, description, created_at
      ) VALUES (
        v_referrer_uid::text,
        v_bonus_coins,
        'referral',
        format('Referral bonus (+%s G-Coins) for inviting %s', v_bonus_coins, v_referred_name),
        now()
      );
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END;

  RETURN jsonb_build_object(
    'ok', true,
    'status', 'credited',
    'coins_awarded', v_bonus_coins,
    'claim_id', v_inserted_claim_id,
    'referrer_user_id', v_referrer_uid,
    'referrer_name', v_referrer_name,
    'referral_code', v_canonical_code,
    'balance_after', v_referred_balance_after,
    'message', format('Referral linked! +%s G-Coins credited to your wallet.', v_bonus_coins)
  );
END;
$$;

-- Restrict execution strictly to signed-in `authenticated` users
REVOKE ALL ON FUNCTION public.claim_referral_bonus(text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.claim_referral_bonus(text, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.claim_referral_bonus(text, text) TO authenticated;
