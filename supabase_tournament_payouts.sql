-- ============================================================================
-- Gamers ID: Post-Approval Direct Tournament Payout Requests Schema & RLS
-- File: supabase_tournament_payouts.sql
-- ============================================================================
-- 1. Creates public.tournament_payout_requests with UNIQUE(tournament_id, user_id)
--    so each winning team member can submit payout details once per tournament.
-- 2. Enforces strict status values: pending_details, submitted, paid, rejected.
-- 3. Enforces Row Level Security (RLS) so members can only read/submit their own
--    payout details, while only admins can create/approve/mark paid/reject rows,
--    upload payout receipt proof URLs, and update reference notes.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.tournament_payout_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tournament_id text NOT NULL,
  tournament_title text NOT NULL DEFAULT 'Tournament Victory',
  game_name text NOT NULL DEFAULT 'Free Fire',
  team_id text NOT NULL DEFAULT '',
  team_name text NOT NULL DEFAULT 'Winning Team',
  user_id uuid NOT NULL,
  member_name text,
  total_prize_pool_pkr integer NOT NULL DEFAULT 0 CHECK (total_prize_pool_pkr >= 0),
  team_member_count integer NOT NULL DEFAULT 1 CHECK (team_member_count >= 1),
  calculated_share_pkr integer NOT NULL DEFAULT 0 CHECK (calculated_share_pkr >= 0),
  payout_method text CHECK (
    payout_method IS NULL OR payout_method IN ('easypaisa', 'jazzcash', 'bank_iban')
  ),
  bank_name text,
  account_holder_name text,
  account_number text,
  status text NOT NULL DEFAULT 'pending_details' CHECK (
    status IN ('pending_details', 'submitted', 'paid', 'rejected')
  ),
  reference_note text,
  proof_image_url text,
  approved_by text,
  approved_at timestamptz NOT NULL DEFAULT now(),
  submitted_at timestamptz,
  paid_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT tournament_payout_requests_unique_user_tournament
    UNIQUE (tournament_id, user_id)
);

ALTER TABLE public.tournament_payout_requests
  ADD COLUMN IF NOT EXISTS proof_image_url text;

CREATE INDEX IF NOT EXISTS idx_tournament_payout_requests_user_id
  ON public.tournament_payout_requests (user_id);

CREATE INDEX IF NOT EXISTS idx_tournament_payout_requests_status
  ON public.tournament_payout_requests (status, updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_tournament_payout_requests_tournament_id
  ON public.tournament_payout_requests (tournament_id);

-- Helper trigger to keep updated_at current and prevent members from
-- tampering with calculated_share_pkr or setting status to 'paid' directly.
CREATE OR REPLACE FUNCTION public.guard_tournament_payout_request_mutations()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_caller_uid uuid := auth.uid();
  v_is_admin boolean := false;
BEGIN
  NEW.updated_at := now();

  -- Allow service role / SQL editor calls without auth.uid()
  IF v_caller_uid IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT EXISTS (
    SELECT 1
      FROM public.users u
     WHERE (u.id = v_caller_uid OR u.uid = v_caller_uid::text)
       AND (
         lower(coalesce(u.role, '')) IN ('admin', 'super_admin', 'superadmin', 'owner')
         OR coalesce(u.is_admin, false) = true
       )
  ) INTO v_is_admin;

  IF v_is_admin THEN
    RETURN NEW;
  END IF;

  -- Non-admin callers may only submit/update their own payout details
  IF NEW.user_id IS DISTINCT FROM v_caller_uid THEN
    RAISE EXCEPTION 'Permission denied: You can only submit your own payout details.'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'UPDATE' THEN
    -- Block duplicate re-submission once already submitted or paid
    IF OLD.status IN ('submitted', 'paid') THEN
      RAISE EXCEPTION 'Duplicate payout submission blocked: your payout details have already been %.', OLD.status
        USING ERRCODE = 'P0001';
    END IF;

    -- Non-admins may only transition to 'submitted' and cannot alter payout amounts or admin notes
    IF NEW.status <> 'submitted' THEN
      RAISE EXCEPTION 'Permission denied: Only admins can change payout status to %.', NEW.status
        USING ERRCODE = '42501';
    END IF;

    NEW.tournament_id := OLD.tournament_id;
    NEW.team_id := OLD.team_id;
    NEW.total_prize_pool_pkr := OLD.total_prize_pool_pkr;
    NEW.team_member_count := OLD.team_member_count;
    NEW.calculated_share_pkr := OLD.calculated_share_pkr;
    NEW.reference_note := OLD.reference_note;
    NEW.proof_image_url := OLD.proof_image_url;
    NEW.approved_by := OLD.approved_by;
    NEW.approved_at := OLD.approved_at;
    NEW.paid_at := OLD.paid_at;
    NEW.submitted_at := coalesce(NEW.submitted_at, now());
  ELSIF TG_OP = 'INSERT' THEN
    IF NEW.status NOT IN ('pending_details', 'submitted') THEN
      RAISE EXCEPTION 'Permission denied: Invalid initial payout status.'
        USING ERRCODE = '42501';
    END IF;
    NEW.reference_note := NULL;
    NEW.proof_image_url := NULL;
    NEW.paid_at := NULL;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_tournament_payout_requests ON public.tournament_payout_requests;
CREATE TRIGGER trg_guard_tournament_payout_requests
  BEFORE INSERT OR UPDATE ON public.tournament_payout_requests
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_tournament_payout_request_mutations();

-- Enable Row Level Security
ALTER TABLE public.tournament_payout_requests ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "payout_requests_select_own_or_admin" ON public.tournament_payout_requests;
CREATE POLICY "payout_requests_select_own_or_admin"
  ON public.tournament_payout_requests
  FOR SELECT
  TO authenticated
  USING (
    user_id = auth.uid()
    OR EXISTS (
      SELECT 1
        FROM public.users u
       WHERE (u.id = auth.uid() OR u.uid = auth.uid()::text)
         AND (
           lower(coalesce(u.role, '')) IN ('admin', 'super_admin', 'superadmin', 'owner')
           OR coalesce(u.is_admin, false) = true
         )
    )
  );

DROP POLICY IF EXISTS "payout_requests_insert_own_or_admin" ON public.tournament_payout_requests;
CREATE POLICY "payout_requests_insert_own_or_admin"
  ON public.tournament_payout_requests
  FOR INSERT
  TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1
        FROM public.users u
       WHERE (u.id = auth.uid() OR u.uid = auth.uid()::text)
         AND (
           lower(coalesce(u.role, '')) IN ('admin', 'super_admin', 'superadmin', 'owner')
           OR coalesce(u.is_admin, false) = true
         )
    )
    OR (
      user_id = auth.uid()
      AND EXISTS (
        SELECT 1
          FROM public.tournaments t
         WHERE t.id::text = tournament_id
           AND (
             lower(coalesce(t.proof_status, '')) IN ('approved', 'accepted')
             OR lower(coalesce(t.status, '')) = 'completed'
           )
           AND t.winner_team_id IS NOT NULL
      )
    )
  );

DROP POLICY IF EXISTS "payout_requests_update_own_or_admin" ON public.tournament_payout_requests;
CREATE POLICY "payout_requests_update_own_or_admin"
  ON public.tournament_payout_requests
  FOR UPDATE
  TO authenticated
  USING (
    user_id = auth.uid()
    OR EXISTS (
      SELECT 1
        FROM public.users u
       WHERE (u.id = auth.uid() OR u.uid = auth.uid()::text)
         AND (
           lower(coalesce(u.role, '')) IN ('admin', 'super_admin', 'superadmin', 'owner')
           OR coalesce(u.is_admin, false) = true
         )
    )
  )
  WITH CHECK (
    user_id = auth.uid()
    OR EXISTS (
      SELECT 1
        FROM public.users u
       WHERE (u.id = auth.uid() OR u.uid = auth.uid()::text)
         AND (
           lower(coalesce(u.role, '')) IN ('admin', 'super_admin', 'superadmin', 'owner')
           OR coalesce(u.is_admin, false) = true
         )
    )
  );
