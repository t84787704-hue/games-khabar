-- ============================================================================
-- Gamers ID: Enforce Official Payment Account for HOST Tournaments
--            & Host Commission Tracking
-- File: supabase/migrations/20261231_host_official_payment_lock.sql
-- ============================================================================
-- 1. Ensures `host_id` and official payment columns exist on `public.tournaments`
--    and backfills `host_id` from `created_by`.
-- 2. Adds a SECURITY DEFINER BEFORE INSERT OR UPDATE trigger on
--    `public.tournaments` that IGNORES any client-supplied payment details
--    from non-admin (HOST) accounts, force-sets `payment_method`,
--    `payment_account_title`, and `payment_account_number` from the central
--    `public.app_settings` row (`key = 'payment_accounts'`), strips any
--    smuggled `[PAY_ACC:...]` token from `rules`, and locks `host_id`/`created_by`.
-- 3. Hardens RLS on `public.app_settings` so only Admins can edit official
--    payment accounts (Hosts/Players have read-only access).
-- 4. Provides `public.host_tournament_commission_summary` view so Admins can
--    track `host_id`, `tournament_title`, paid participant count, and list of
--    confirmed paid participants per hosted tournament.
-- ============================================================================

-- 1. Columns & index for host commission tracking + payment fields
ALTER TABLE public.tournaments
  ADD COLUMN IF NOT EXISTS host_id text,
  ADD COLUMN IF NOT EXISTS payment_method text,
  ADD COLUMN IF NOT EXISTS payment_account_title text,
  ADD COLUMN IF NOT EXISTS payment_account_number text;

UPDATE public.tournaments
   SET host_id = created_by::text
 WHERE (host_id IS NULL OR btrim(host_id) = '')
   AND created_by IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_tournaments_host_id
  ON public.tournaments (host_id);

-- 2. Admin check helper (consistent across profiles.role and users.is_admin)
CREATE OR REPLACE FUNCTION public.is_gamers_id_admin(p_uid uuid)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin boolean := false;
BEGIN
  IF p_uid IS NULL THEN
    RETURN false;
  END IF;

  -- Check profiles.role = 'admin'
  IF to_regclass('public.profiles') IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1
        FROM public.profiles p
       WHERE p.id::text = p_uid::text
         AND lower(coalesce(p.role, '')) IN ('admin', 'super_admin', 'superadmin', 'owner')
    ) INTO v_admin;
    IF v_admin THEN
      RETURN true;
    END IF;
  END IF;

  -- Check users.is_admin / users.role
  IF to_regclass('public.users') IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1
        FROM public.users u
       WHERE (u.id::text = p_uid::text OR u.uid::text = p_uid::text)
         AND (
           coalesce(u.is_admin, false) = true
           OR lower(coalesce(u.role, '')) IN ('admin', 'super_admin', 'superadmin', 'owner')
         )
    ) INTO v_admin;
  END IF;

  RETURN coalesce(v_admin, false);
END;
$$;

-- 3. Resolve centralized official payment account from public.app_settings
CREATE OR REPLACE FUNCTION public.get_official_primary_payment_account()
RETURNS TABLE (
  payment_method text,
  payment_account_title text,
  payment_account_number text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_val jsonb;
  v_entry jsonb;
  v_num text;
  v_title text;
BEGIN
  IF to_regclass('public.app_settings') IS NULL THEN
    RETURN QUERY SELECT NULL::text, NULL::text, NULL::text;
    RETURN;
  END IF;

  SELECT s.value
    INTO v_val
    FROM public.app_settings s
   WHERE s.key = 'payment_accounts'
   LIMIT 1;

  -- Fallback to legacy key if payment_accounts has not been created yet
  IF v_val IS NULL THEN
    SELECT s.value
      INTO v_val
      FROM public.app_settings s
     WHERE s.key = 'admin_payment_account'
     LIMIT 1;
  END IF;

  IF v_val IS NULL THEN
    RETURN QUERY SELECT NULL::text, NULL::text, NULL::text;
    RETURN;
  END IF;

  -- Priority order across the 5 official methods in key = 'payment_accounts'
  IF nullif(btrim(coalesce(v_val->'easypaisa'->>'number', '')), '') IS NOT NULL THEN
    RETURN QUERY SELECT
      'EasyPaisa'::text,
      nullif(btrim(coalesce(v_val->'easypaisa'->>'title', '')), ''),
      btrim(v_val->'easypaisa'->>'number');
    RETURN;
  END IF;

  IF nullif(btrim(coalesce(v_val->'jazzcash'->>'number', '')), '') IS NOT NULL THEN
    RETURN QUERY SELECT
      'JazzCash'::text,
      nullif(btrim(coalesce(v_val->'jazzcash'->>'title', '')), ''),
      btrim(v_val->'jazzcash'->>'number');
    RETURN;
  END IF;

  IF nullif(btrim(coalesce(v_val->'sadapay'->>'number', '')), '') IS NOT NULL THEN
    RETURN QUERY SELECT
      'SadaPay'::text,
      nullif(btrim(coalesce(v_val->'sadapay'->>'title', '')), ''),
      btrim(v_val->'sadapay'->>'number');
    RETURN;
  END IF;

  IF nullif(btrim(coalesce(v_val->'nayapay'->>'number', '')), '') IS NOT NULL THEN
    RETURN QUERY SELECT
      'NayaPay'::text,
      nullif(btrim(coalesce(v_val->'nayapay'->>'title', '')), ''),
      btrim(v_val->'nayapay'->>'number');
    RETURN;
  END IF;

  IF nullif(btrim(coalesce(v_val->'bank_transfer'->>'number', '')), '') IS NOT NULL THEN
    RETURN QUERY SELECT
      'Bank Transfer'::text,
      nullif(btrim(coalesce(v_val->'bank_transfer'->>'title', '')), ''),
      btrim(v_val->'bank_transfer'->>'number');
    RETURN;
  END IF;

  -- Legacy flat shape fallback (`admin_payment_account`)
  v_num := nullif(btrim(coalesce(v_val->>'account_number', v_val->>'number', '')), '');
  v_title := nullif(btrim(coalesce(v_val->>'account_title', v_val->>'title', '')), '');
  IF v_num IS NOT NULL THEN
    RETURN QUERY SELECT
      coalesce(nullif(btrim(coalesce(v_val->>'method', '')), ''), 'EasyPaisa'),
      v_title,
      v_num;
    RETURN;
  END IF;

  RETURN QUERY SELECT NULL::text, NULL::text, NULL::text;
END;
$$;

-- 4. BEFORE INSERT OR UPDATE trigger on public.tournaments
--    Enforces official payment account and immutable host_id for all HOSTs.
CREATE OR REPLACE FUNCTION public.enforce_host_official_payment_account()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_caller_uid uuid := auth.uid();
  v_is_admin boolean := false;
  v_official record;
BEGIN
  -- Keep host_id synced for service-role / SQL editor writes
  IF v_caller_uid IS NULL THEN
    IF (NEW.host_id IS NULL OR btrim(NEW.host_id) = '') AND NEW.created_by IS NOT NULL THEN
      NEW.host_id := NEW.created_by::text;
    END IF;
    RETURN NEW;
  END IF;

  v_is_admin := public.is_gamers_id_admin(v_caller_uid);

  IF v_is_admin THEN
    IF (NEW.host_id IS NULL OR btrim(NEW.host_id) = '') AND NEW.created_by IS NOT NULL THEN
      NEW.host_id := NEW.created_by::text;
    END IF;
    RETURN NEW;
  END IF;

  -- Non-admin (HOST) caller: lock ownership / commission host_id
  IF TG_OP = 'INSERT' THEN
    NEW.created_by := v_caller_uid;
    NEW.host_id := v_caller_uid::text;
  ELSIF TG_OP = 'UPDATE' THEN
    IF coalesce(OLD.created_by::text, '') <> v_caller_uid::text
       AND coalesce(OLD.host_id, '') <> v_caller_uid::text THEN
      RAISE EXCEPTION 'Permission denied: You can only edit tournaments you created.'
        USING ERRCODE = '42501';
    END IF;
    NEW.created_by := OLD.created_by;
    NEW.host_id := coalesce(nullif(btrim(OLD.host_id), ''), OLD.created_by::text);
  END IF;

  -- Ignore ANY client-supplied payment details and force-set official account
  SELECT *
    INTO v_official
    FROM public.get_official_primary_payment_account()
   LIMIT 1;

  NEW.payment_method := v_official.payment_method;
  NEW.payment_account_title := v_official.payment_account_title;
  NEW.payment_account_number := v_official.payment_account_number;

  -- Strip any client-smuggled [PAY_ACC:...] token from rules
  IF NEW.rules IS NOT NULL THEN
    NEW.rules := btrim(regexp_replace(NEW.rules, '\[PAY_ACC:[^\]]*\]', '', 'gi'));
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_enforce_host_official_payment_account ON public.tournaments;
CREATE TRIGGER trg_enforce_host_official_payment_account
  BEFORE INSERT OR UPDATE ON public.tournaments
  FOR EACH ROW
  EXECUTE FUNCTION public.enforce_host_official_payment_account();

-- 5. Lock public.app_settings writes strictly to Admins (read-only for Hosts/Users)
DO $$
BEGIN
  IF to_regclass('public.app_settings') IS NOT NULL THEN
    ALTER TABLE public.app_settings ENABLE ROW LEVEL SECURITY;

    DROP POLICY IF EXISTS "app_settings_read_payment_accounts" ON public.app_settings;
    CREATE POLICY "app_settings_read_payment_accounts"
      ON public.app_settings
      FOR SELECT
      TO authenticated
      USING (key IN ('payment_accounts', 'admin_payment_account'));

    DROP POLICY IF EXISTS "app_settings_admin_write_only" ON public.app_settings;
    CREATE POLICY "app_settings_admin_write_only"
      ON public.app_settings
      FOR ALL
      TO authenticated
      USING (public.is_gamers_id_admin(auth.uid()))
      WITH CHECK (public.is_gamers_id_admin(auth.uid()));
  END IF;
END;
$$;

-- 6. Commission tracking view: host_id, tournament_title, paid count & list
CREATE OR REPLACE VIEW public.host_tournament_commission_summary
WITH (security_invoker = true) AS
SELECT
  t.id::text AS tournament_id,
  t.title AS tournament_title,
  coalesce(nullif(btrim(t.host_id), ''), t.created_by::text) AS host_id,
  coalesce(p.display_name, p.username, '') AS host_name,
  t.game_name,
  t.match_format,
  t.status,
  t.match_time,
  coalesce(t.entry_fee_per_player, 0) AS entry_fee_per_player,
  coalesce(t.entry_fee_per_team, 0) AS entry_fee_per_team,
  coalesce(paid.paid_participants_count, 0) AS paid_participants_count,
  coalesce(regs.registered_slots_count, 0) AS registered_slots_count,
  coalesce(paid.total_paid_entry_pkr, 0) AS total_paid_entry_pkr,
  coalesce(paid.paid_participants, '[]'::jsonb) AS paid_participants,
  t.created_at
FROM public.tournaments t
LEFT JOIN public.profiles p
  ON p.id::text = coalesce(nullif(btrim(t.host_id), ''), t.created_by::text)
LEFT JOIN LATERAL (
  SELECT
    count(*)::integer AS paid_participants_count,
    coalesce(sum(coalesce(rc.share_amount_pkr, 0)), 0)::integer AS total_paid_entry_pkr,
    coalesce(
      jsonb_agg(
        jsonb_build_object(
          'claim_code', rc.claim_code,
          'user_id', rc.user_id,
          'player_name', rc.player_ign,
          'team_id', rc.team_id,
          'team_name', rc.team_name,
          'amount_pkr', coalesce(rc.share_amount_pkr, 0),
          'created_at', rc.created_at
        )
        ORDER BY rc.created_at ASC
      ),
      '[]'::jsonb
    ) AS paid_participants
  FROM public.reward_claims rc
  WHERE rc.status = 'delivered'
    AND (
      rc.week_key LIKE ('entry_fee_pay_' || t.id::text || '_%')
      OR (
        rc.player_uid = 'ENTRY_FEE_PAYMENT'
        AND rc.week_key LIKE ('entry_fee_pay_' || t.id::text || '%')
      )
    )
) paid ON true
LEFT JOIN LATERAL (
  SELECT count(*)::integer AS registered_slots_count
  FROM public.tournament_registrations tr
  WHERE tr.tournament_id::text = t.id::text
) regs ON true
WHERE public.is_gamers_id_admin(auth.uid())
   OR coalesce(nullif(btrim(t.host_id), ''), t.created_by::text) = auth.uid()::text;

GRANT SELECT ON public.host_tournament_commission_summary TO authenticated;
