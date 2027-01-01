-- ============================================================================
-- Gamers ID: Persistent Admin Payment Accounts (Decoupled from Tournaments)
-- File: supabase/migrations/20261231_persistent_admin_payment_accounts.sql
-- ============================================================================
-- Fixes the lifecycle bug where deleting/finishing an Official Tournament
-- caused Hosted Tournaments to lose the Admin payment account number.
--
-- 1. Creates standalone `public.admin_payment_accounts` keyed by `method_key`
--    (`easypaisa`, `jazzcash`, `sadapay`, `nayapay`, `bank_transfer`) with
--    `is_active` toggle and ZERO foreign keys to `public.tournaments`
--    (no ON DELETE CASCADE from tournaments is possible).
-- 2. Backfills existing accounts from `public.app_settings` (`payment_accounts`
--    / `admin_payment_account`) and rescues any existing payment number from
--    `public.tournaments` if `admin_payment_accounts` is empty.
-- 3. Mirrors active/saved accounts back into `public.app_settings`
--    (`key = 'payment_accounts'`) via trigger for seamless compatibility.
-- 4. Updates `public.get_official_primary_payment_account()` to read from
--    `public.admin_payment_accounts` (where `is_active = true`) FIRST, with
--    fallback to `public.app_settings`.
-- 5. Applies strict RLS: authenticated players/hosts can SELECT only active
--    accounts; ONLY Admins can INSERT, UPDATE, enable/disable, or DELETE.
-- ============================================================================

-- 1. Ensure Admin role helper exists (consistent with host lock migration)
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

-- 2. Dedicated persistent table (strictly decoupled from public.tournaments)
CREATE TABLE IF NOT EXISTS public.admin_payment_accounts (
  method_key text PRIMARY KEY CHECK (
    method_key IN ('easypaisa', 'jazzcash', 'sadapay', 'nayapay', 'bank_transfer')
  ),
  display_method text NOT NULL,
  account_title text NOT NULL DEFAULT '',
  account_number text NOT NULL,
  bank_name text NOT NULL DEFAULT '',
  instructions text NOT NULL DEFAULT '',
  is_active boolean NOT NULL DEFAULT true,
  updated_by uuid NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_admin_payment_accounts_active
  ON public.admin_payment_accounts (is_active);

-- Ensure public.app_settings also exists without any FK to public.tournaments
CREATE TABLE IF NOT EXISTS public.app_settings (
  key text PRIMARY KEY,
  value jsonb NOT NULL DEFAULT '{}'::jsonb,
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- Defensive guard: drop any accidental FK linking payment account tables to tournaments
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT con.conname, cls.relname AS table_name
      FROM pg_constraint con
      JOIN pg_class cls ON cls.oid = con.conrelid
      JOIN pg_namespace nsp ON nsp.oid = cls.relnamespace
      JOIN pg_class ref_cls ON ref_cls.oid = con.confrelid
     WHERE nsp.nspname = 'public'
       AND cls.relname IN ('admin_payment_accounts', 'app_settings')
       AND ref_cls.relname = 'tournaments'
       AND con.contype = 'f'
  LOOP
    EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT IF EXISTS %I', r.table_name, r.conname);
  END LOOP;
END;
$$;

-- 3. Backfill from existing public.app_settings (`payment_accounts` / `admin_payment_account`)
DO $$
DECLARE
  v_val jsonb;
  v_num text;
  v_title text;
  v_bank text;
  v_inst text;
  v_active boolean;
  v_method text;
  v_key text;
  v_t record;
BEGIN
  SELECT s.value
    INTO v_val
    FROM public.app_settings s
   WHERE s.key = 'payment_accounts'
   LIMIT 1;

  IF v_val IS NOT NULL THEN
    -- easypaisa
    v_num := nullif(btrim(coalesce(v_val->'easypaisa'->>'number', '')), '');
    IF v_num IS NOT NULL THEN
      INSERT INTO public.admin_payment_accounts (
        method_key, display_method, account_title, account_number, bank_name, instructions, is_active
      ) VALUES (
        'easypaisa', 'EasyPaisa',
        btrim(coalesce(v_val->'easypaisa'->>'title', '')),
        v_num, '',
        btrim(coalesce(v_val->'easypaisa'->>'instructions', '')),
        coalesce((v_val->'easypaisa'->>'is_active')::boolean, true)
      ) ON CONFLICT (method_key) DO NOTHING;
    END IF;

    -- jazzcash
    v_num := nullif(btrim(coalesce(v_val->'jazzcash'->>'number', '')), '');
    IF v_num IS NOT NULL THEN
      INSERT INTO public.admin_payment_accounts (
        method_key, display_method, account_title, account_number, bank_name, instructions, is_active
      ) VALUES (
        'jazzcash', 'JazzCash',
        btrim(coalesce(v_val->'jazzcash'->>'title', '')),
        v_num, '',
        btrim(coalesce(v_val->'jazzcash'->>'instructions', '')),
        coalesce((v_val->'jazzcash'->>'is_active')::boolean, true)
      ) ON CONFLICT (method_key) DO NOTHING;
    END IF;

    -- sadapay
    v_num := nullif(btrim(coalesce(v_val->'sadapay'->>'number', '')), '');
    IF v_num IS NOT NULL THEN
      INSERT INTO public.admin_payment_accounts (
        method_key, display_method, account_title, account_number, bank_name, instructions, is_active
      ) VALUES (
        'sadapay', 'SadaPay',
        btrim(coalesce(v_val->'sadapay'->>'title', '')),
        v_num, '',
        btrim(coalesce(v_val->'sadapay'->>'instructions', '')),
        coalesce((v_val->'sadapay'->>'is_active')::boolean, true)
      ) ON CONFLICT (method_key) DO NOTHING;
    END IF;

    -- nayapay
    v_num := nullif(btrim(coalesce(v_val->'nayapay'->>'number', '')), '');
    IF v_num IS NOT NULL THEN
      INSERT INTO public.admin_payment_accounts (
        method_key, display_method, account_title, account_number, bank_name, instructions, is_active
      ) VALUES (
        'nayapay', 'NayaPay',
        btrim(coalesce(v_val->'nayapay'->>'title', '')),
        v_num, '',
        btrim(coalesce(v_val->'nayapay'->>'instructions', '')),
        coalesce((v_val->'nayapay'->>'is_active')::boolean, true)
      ) ON CONFLICT (method_key) DO NOTHING;
    END IF;

    -- bank_transfer
    v_num := nullif(btrim(coalesce(v_val->'bank_transfer'->>'number', '')), '');
    IF v_num IS NOT NULL THEN
      INSERT INTO public.admin_payment_accounts (
        method_key, display_method, account_title, account_number, bank_name, instructions, is_active
      ) VALUES (
        'bank_transfer', 'Bank Transfer',
        btrim(coalesce(v_val->'bank_transfer'->>'title', '')),
        v_num,
        btrim(coalesce(v_val->'bank_transfer'->>'bank_name', '')),
        btrim(coalesce(v_val->'bank_transfer'->>'instructions', '')),
        coalesce((v_val->'bank_transfer'->>'is_active')::boolean, true)
      ) ON CONFLICT (method_key) DO NOTHING;
    END IF;
  END IF;

  -- Legacy single-account fallback (`admin_payment_account`)
  IF NOT EXISTS (SELECT 1 FROM public.admin_payment_accounts) THEN
    SELECT s.value
      INTO v_val
      FROM public.app_settings s
     WHERE s.key = 'admin_payment_account'
     LIMIT 1;
    IF v_val IS NOT NULL THEN
      v_num := nullif(btrim(coalesce(v_val->>'account_number', v_val->>'number', '')), '');
      IF v_num IS NOT NULL THEN
        v_method := coalesce(nullif(btrim(coalesce(v_val->>'method', '')), ''), 'EasyPaisa');
        v_key := CASE
          WHEN lower(v_method) LIKE '%jazz%' THEN 'jazzcash'
          WHEN lower(v_method) LIKE '%sada%' THEN 'sadapay'
          WHEN lower(v_method) LIKE '%naya%' THEN 'nayapay'
          WHEN lower(v_method) LIKE '%bank%' THEN 'bank_transfer'
          ELSE 'easypaisa'
        END;
        INSERT INTO public.admin_payment_accounts (
          method_key, display_method, account_title, account_number, bank_name, instructions, is_active
        ) VALUES (
          v_key,
          CASE v_key
            WHEN 'jazzcash' THEN 'JazzCash'
            WHEN 'sadapay' THEN 'SadaPay'
            WHEN 'nayapay' THEN 'NayaPay'
            WHEN 'bank_transfer' THEN 'Bank Transfer'
            ELSE 'EasyPaisa'
          END,
          btrim(coalesce(v_val->>'account_title', v_val->>'title', '')),
          v_num,
          btrim(coalesce(v_val->>'bank_name', '')),
          btrim(coalesce(v_val->>'instructions', '')),
          true
        ) ON CONFLICT (method_key) DO NOTHING;
      END IF;
    END IF;
  END IF;

  -- One-time rescue from latest official tournament if still empty
  IF NOT EXISTS (SELECT 1 FROM public.admin_payment_accounts)
     AND to_regclass('public.tournaments') IS NOT NULL THEN
    FOR v_t IN
      SELECT payment_method, payment_account_title, payment_account_number
        FROM public.tournaments
       WHERE nullif(btrim(coalesce(payment_account_number, '')), '') IS NOT NULL
       ORDER BY updated_at DESC NULLS LAST, created_at DESC NULLS LAST
       LIMIT 5
    LOOP
      v_method := coalesce(nullif(btrim(coalesce(v_t.payment_method, '')), ''), 'EasyPaisa');
      v_key := CASE
        WHEN lower(v_method) LIKE '%jazz%' THEN 'jazzcash'
        WHEN lower(v_method) LIKE '%sada%' THEN 'sadapay'
        WHEN lower(v_method) LIKE '%naya%' THEN 'nayapay'
        WHEN lower(v_method) LIKE '%bank%' THEN 'bank_transfer'
        ELSE 'easypaisa'
      END;
      INSERT INTO public.admin_payment_accounts (
        method_key, display_method, account_title, account_number, is_active
      ) VALUES (
        v_key,
        CASE v_key
          WHEN 'jazzcash' THEN 'JazzCash'
          WHEN 'sadapay' THEN 'SadaPay'
          WHEN 'nayapay' THEN 'NayaPay'
          WHEN 'bank_transfer' THEN 'Bank Transfer'
          ELSE 'EasyPaisa'
        END,
        btrim(coalesce(v_t.payment_account_title, '')),
        btrim(v_t.payment_account_number),
        true
      ) ON CONFLICT (method_key) DO NOTHING;
    END LOOP;
  END IF;
END;
$$;

-- 4. Keep public.app_settings (`key = 'payment_accounts'`) automatically mirrored
CREATE OR REPLACE FUNCTION public.sync_admin_payment_accounts_to_app_settings()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_payload jsonb;
  v_ep public.admin_payment_accounts%ROWTYPE;
  v_jc public.admin_payment_accounts%ROWTYPE;
  v_sp public.admin_payment_accounts%ROWTYPE;
  v_np public.admin_payment_accounts%ROWTYPE;
  v_bt public.admin_payment_accounts%ROWTYPE;
BEGIN
  SELECT * INTO v_ep FROM public.admin_payment_accounts WHERE method_key = 'easypaisa';
  SELECT * INTO v_jc FROM public.admin_payment_accounts WHERE method_key = 'jazzcash';
  SELECT * INTO v_sp FROM public.admin_payment_accounts WHERE method_key = 'sadapay';
  SELECT * INTO v_np FROM public.admin_payment_accounts WHERE method_key = 'nayapay';
  SELECT * INTO v_bt FROM public.admin_payment_accounts WHERE method_key = 'bank_transfer';

  v_payload := jsonb_build_object(
    'easypaisa', jsonb_build_object(
      'title', coalesce(v_ep.account_title, ''),
      'number', coalesce(v_ep.account_number, ''),
      'instructions', coalesce(v_ep.instructions, ''),
      'is_active', coalesce(v_ep.is_active, true)
    ),
    'jazzcash', jsonb_build_object(
      'title', coalesce(v_jc.account_title, ''),
      'number', coalesce(v_jc.account_number, ''),
      'instructions', coalesce(v_jc.instructions, ''),
      'is_active', coalesce(v_jc.is_active, true)
    ),
    'sadapay', jsonb_build_object(
      'title', coalesce(v_sp.account_title, ''),
      'number', coalesce(v_sp.account_number, ''),
      'instructions', coalesce(v_sp.instructions, ''),
      'is_active', coalesce(v_sp.is_active, true)
    ),
    'nayapay', jsonb_build_object(
      'title', coalesce(v_np.account_title, ''),
      'number', coalesce(v_np.account_number, ''),
      'instructions', coalesce(v_np.instructions, ''),
      'is_active', coalesce(v_np.is_active, true)
    ),
    'bank_transfer', jsonb_build_object(
      'title', coalesce(v_bt.account_title, ''),
      'number', coalesce(v_bt.account_number, ''),
      'bank_name', coalesce(v_bt.bank_name, ''),
      'instructions', coalesce(v_bt.instructions, ''),
      'is_active', coalesce(v_bt.is_active, true)
    )
  );

  INSERT INTO public.app_settings (key, value, updated_at)
  VALUES ('payment_accounts', v_payload, now())
  ON CONFLICT (key) DO UPDATE
    SET value = EXCLUDED.value,
        updated_at = EXCLUDED.updated_at;

  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_admin_payment_accounts_to_app_settings
  ON public.admin_payment_accounts;
CREATE TRIGGER trg_sync_admin_payment_accounts_to_app_settings
  AFTER INSERT OR UPDATE OR DELETE ON public.admin_payment_accounts
  FOR EACH STATEMENT
  EXECUTE FUNCTION public.sync_admin_payment_accounts_to_app_settings();

-- 5. Update official primary payment resolver to read persistent table FIRST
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
  v_row record;
  v_val jsonb;
  v_num text;
  v_title text;
BEGIN
  -- 1) Primary persistent store: public.admin_payment_accounts (active rows only)
  IF to_regclass('public.admin_payment_accounts') IS NOT NULL THEN
    SELECT a.display_method, a.account_title, a.account_number
      INTO v_row
      FROM public.admin_payment_accounts a
     WHERE a.is_active = true
       AND nullif(btrim(coalesce(a.account_number, '')), '') IS NOT NULL
     ORDER BY CASE a.method_key
       WHEN 'easypaisa' THEN 1
       WHEN 'jazzcash' THEN 2
       WHEN 'sadapay' THEN 3
       WHEN 'nayapay' THEN 4
       WHEN 'bank_transfer' THEN 5
       ELSE 99
     END
     LIMIT 1;

    IF FOUND THEN
      RETURN QUERY SELECT
        v_row.display_method::text,
        nullif(btrim(coalesce(v_row.account_title, '')), ''),
        btrim(v_row.account_number);
      RETURN;
    END IF;
  END IF;

  -- 2) Fallback: public.app_settings (`payment_accounts` -> `admin_payment_account`)
  IF to_regclass('public.app_settings') IS NULL THEN
    RETURN QUERY SELECT NULL::text, NULL::text, NULL::text;
    RETURN;
  END IF;

  SELECT s.value
    INTO v_val
    FROM public.app_settings s
   WHERE s.key = 'payment_accounts'
   LIMIT 1;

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

  IF nullif(btrim(coalesce(v_val->'easypaisa'->>'number', '')), '') IS NOT NULL
     AND coalesce((v_val->'easypaisa'->>'is_active')::boolean, true) = true THEN
    RETURN QUERY SELECT
      'EasyPaisa'::text,
      nullif(btrim(coalesce(v_val->'easypaisa'->>'title', '')), ''),
      btrim(v_val->'easypaisa'->>'number');
    RETURN;
  END IF;

  IF nullif(btrim(coalesce(v_val->'jazzcash'->>'number', '')), '') IS NOT NULL
     AND coalesce((v_val->'jazzcash'->>'is_active')::boolean, true) = true THEN
    RETURN QUERY SELECT
      'JazzCash'::text,
      nullif(btrim(coalesce(v_val->'jazzcash'->>'title', '')), ''),
      btrim(v_val->'jazzcash'->>'number');
    RETURN;
  END IF;

  IF nullif(btrim(coalesce(v_val->'sadapay'->>'number', '')), '') IS NOT NULL
     AND coalesce((v_val->'sadapay'->>'is_active')::boolean, true) = true THEN
    RETURN QUERY SELECT
      'SadaPay'::text,
      nullif(btrim(coalesce(v_val->'sadapay'->>'title', '')), ''),
      btrim(v_val->'sadapay'->>'number');
    RETURN;
  END IF;

  IF nullif(btrim(coalesce(v_val->'nayapay'->>'number', '')), '') IS NOT NULL
     AND coalesce((v_val->'nayapay'->>'is_active')::boolean, true) = true THEN
    RETURN QUERY SELECT
      'NayaPay'::text,
      nullif(btrim(coalesce(v_val->'nayapay'->>'title', '')), ''),
      btrim(v_val->'nayapay'->>'number');
    RETURN;
  END IF;

  IF nullif(btrim(coalesce(v_val->'bank_transfer'->>'number', '')), '') IS NOT NULL
     AND coalesce((v_val->'bank_transfer'->>'is_active')::boolean, true) = true THEN
    RETURN QUERY SELECT
      'Bank Transfer'::text,
      nullif(btrim(coalesce(v_val->'bank_transfer'->>'title', '')), ''),
      btrim(v_val->'bank_transfer'->>'number');
    RETURN;
  END IF;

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

-- 6. Strict RLS: Players/Hosts read active accounts only; Admins manage CRUD
ALTER TABLE public.admin_payment_accounts ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "admin_payment_accounts_select_active" ON public.admin_payment_accounts;
CREATE POLICY "admin_payment_accounts_select_active"
  ON public.admin_payment_accounts
  FOR SELECT
  TO authenticated
  USING (is_active = true OR public.is_gamers_id_admin(auth.uid()));

DROP POLICY IF EXISTS "admin_payment_accounts_admin_write_only" ON public.admin_payment_accounts;
CREATE POLICY "admin_payment_accounts_admin_write_only"
  ON public.admin_payment_accounts
  FOR ALL
  TO authenticated
  USING (public.is_gamers_id_admin(auth.uid()))
  WITH CHECK (public.is_gamers_id_admin(auth.uid()));

-- Ensure public.app_settings read policy stays active for players & hosts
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

GRANT SELECT, INSERT, UPDATE, DELETE ON public.admin_payment_accounts TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.app_settings TO authenticated;
