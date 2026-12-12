-- ============================================================================
-- Gamers ID: Referral Tracking Table, RLS Policies & Backfill Migration
-- Safe to run multiple times in Supabase SQL Editor (idempotent)
-- ============================================================================

-- 1. Ensure `referred_by` exists on `public.users`
ALTER TABLE public.users
  ADD COLUMN IF NOT EXISTS referred_by TEXT;

CREATE INDEX IF NOT EXISTS idx_users_referred_by
  ON public.users (referred_by)
  WHERE referred_by IS NOT NULL AND referred_by <> '';

-- 2. Ensure `public.referrals` table exists with consistent columns
CREATE TABLE IF NOT EXISTS public.referrals (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  referrer_id TEXT NOT NULL,
  referred_id TEXT NOT NULL,
  referrer_name TEXT,
  referred_name TEXT,
  referral_code TEXT,
  reward_coins INTEGER NOT NULL DEFAULT 200,
  status TEXT NOT NULL DEFAULT 'completed',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Ensure columns exist even if an older `public.referrals` table already existed
ALTER TABLE public.referrals ADD COLUMN IF NOT EXISTS referrer_id TEXT;
ALTER TABLE public.referrals ADD COLUMN IF NOT EXISTS referred_id TEXT;
ALTER TABLE public.referrals ADD COLUMN IF NOT EXISTS referrer_name TEXT;
ALTER TABLE public.referrals ADD COLUMN IF NOT EXISTS referred_name TEXT;
ALTER TABLE public.referrals ADD COLUMN IF NOT EXISTS referral_code TEXT;
ALTER TABLE public.referrals ADD COLUMN IF NOT EXISTS reward_coins INTEGER DEFAULT 200;
ALTER TABLE public.referrals ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'completed';
ALTER TABLE public.referrals ADD COLUMN IF NOT EXISTS created_at TIMESTAMPTZ DEFAULT NOW();

CREATE UNIQUE INDEX IF NOT EXISTS idx_referrals_unique_referred_id
  ON public.referrals (referred_id)
  WHERE referred_id IS NOT NULL AND referred_id <> '';

CREATE INDEX IF NOT EXISTS idx_referrals_referrer_id
  ON public.referrals (referrer_id);

CREATE INDEX IF NOT EXISTS idx_referrals_created_at
  ON public.referrals (created_at DESC);

-- 3. RLS Policies for `public.referrals`
ALTER TABLE public.referrals ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "referrals_select_authenticated" ON public.referrals;
CREATE POLICY "referrals_select_authenticated"
  ON public.referrals
  FOR SELECT
  TO authenticated
  USING (true);

DROP POLICY IF EXISTS "referrals_insert_self_referred" ON public.referrals;
CREATE POLICY "referrals_insert_self_referred"
  ON public.referrals
  FOR INSERT
  TO authenticated
  WITH CHECK (
    referred_id = auth.uid()::text
    OR EXISTS (
      SELECT 1 FROM public.users u
      WHERE (u.id::text = auth.uid()::text OR u.uid = auth.uid()::text)
        AND COALESCE(u.is_admin, false) = true
    )
  );

-- 4. Backfill existing `public.users.referred_by` rows into `public.referrals`
INSERT INTO public.referrals (
  referrer_id,
  referred_id,
  referrer_name,
  referred_name,
  referral_code,
  reward_coins,
  status,
  created_at
)
SELECT
  COALESCE(ref.id::text, u.referred_by) AS referrer_id,
  COALESCE(u.id::text, u.uid) AS referred_id,
  COALESCE(NULLIF(TRIM(ref.display_name), ''), NULLIF(TRIM(ref.username), ''), u.referred_by) AS referrer_name,
  COALESCE(NULLIF(TRIM(u.display_name), ''), NULLIF(TRIM(u.username), ''), 'New User') AS referred_name,
  'GK' || UPPER(LEFT(REGEXP_REPLACE(COALESCE(ref.id::text, u.referred_by), '[^a-zA-Z0-9]', '', 'g'), 6)) AS referral_code,
  COALESCE(
    (
      SELECT MAX(tx.amount)::integer
      FROM public.coin_transactions tx
      WHERE tx.user_id::text = COALESCE(u.id::text, u.uid)
        AND tx.type = 'referral'
    ),
    200
  ) AS reward_coins,
  'completed' AS status,
  COALESCE(u.created_at, NOW()) AS created_at
FROM public.users u
LEFT JOIN public.users ref
  ON ref.id::text = u.referred_by
  OR ref.uid = u.referred_by
  OR LOWER(ref.username) = LOWER(REPLACE(u.referred_by, '@', ''))
WHERE u.referred_by IS NOT NULL
  AND TRIM(u.referred_by) <> ''
  AND LOWER(TRIM(u.referred_by)) <> 'null'
  AND LOWER(TRIM(u.referred_by)) <> LOWER(COALESCE(u.id::text, u.uid))
ON CONFLICT (referred_id) WHERE (referred_id IS NOT NULL AND referred_id <> '')
DO NOTHING;
