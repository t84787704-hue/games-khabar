-- ============================================================================
-- Gamers ID (games-khabar)
-- 1) Verified RLS policies for public.reward_claims (prevents 42501 while
--    enforcing strict authenticated ownership: auth.uid() = user_id)
-- 2) Verified schema alignment for public.notifications (uses user_id uuid)
-- ============================================================================

-- 1. Ensure RLS is enabled on public.reward_claims with clean authenticated policies
ALTER TABLE IF EXISTS public.reward_claims ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can insert own reward claims" ON public.reward_claims;
CREATE POLICY "Users can insert own reward claims"
  ON public.reward_claims
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can update own reward claims" ON public.reward_claims;
CREATE POLICY "Users can update own reward claims"
  ON public.reward_claims
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can delete own unclaimed reward claims" ON public.reward_claims;
CREATE POLICY "Users can delete own unclaimed reward claims"
  ON public.reward_claims
  FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id AND status = 'unclaimed');

-- 2. Ensure public.notifications uses canonical user_id (uuid) column and indexes
CREATE INDEX IF NOT EXISTS idx_notifications_user_id_created_at
  ON public.notifications (user_id, created_at DESC);
