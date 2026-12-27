-- ============================================================================
-- Gamers ID: Manual Payout Receipt Proof Image Support (Idempotent Migration)
-- File: supabase_payout_proof_receipt.sql
--
-- 1. Adds `proof_image_url` to `public.tournament_payout_requests` if missing.
-- 2. Updates `guard_tournament_payout_request_mutations()` so only admins can
--    set or modify `proof_image_url` and `reference_note` while winners can
--    read their own receipt URL via existing RLS SELECT policy.
-- 3. Ensures the `reward-proofs` Storage bucket exists (public read for receipt
--    previews, admin-only upload for `payout_proofs/` objects).
-- ============================================================================

ALTER TABLE public.tournament_payout_requests
  ADD COLUMN IF NOT EXISTS proof_image_url text;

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

  IF NEW.user_id IS DISTINCT FROM v_caller_uid THEN
    RAISE EXCEPTION 'Permission denied: You can only submit your own payout details.'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF OLD.status IN ('submitted', 'paid') THEN
      RAISE EXCEPTION 'Duplicate payout submission blocked: your payout details have already been %.', OLD.status
        USING ERRCODE = 'P0001';
    END IF;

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

-- Ensure reward-proofs bucket exists for manual payout receipt uploads
INSERT INTO storage.buckets (id, name, public)
VALUES ('reward-proofs', 'reward-proofs', true)
ON CONFLICT (id) DO NOTHING;

-- Allow admins to upload/update payout proof images inside reward-proofs/payout_proofs/
DROP POLICY IF EXISTS "payout_proofs_admin_upload" ON storage.objects;
CREATE POLICY "payout_proofs_admin_upload"
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'reward-proofs'
    AND (storage.foldername(name))[1] = 'payout_proofs'
    AND EXISTS (
      SELECT 1
        FROM public.users u
       WHERE (u.id = auth.uid() OR u.uid = auth.uid()::text)
         AND (
           lower(coalesce(u.role, '')) IN ('admin', 'super_admin', 'superadmin', 'owner')
           OR coalesce(u.is_admin, false) = true
         )
    )
  );

DROP POLICY IF EXISTS "payout_proofs_admin_update" ON storage.objects;
CREATE POLICY "payout_proofs_admin_update"
  ON storage.objects
  FOR UPDATE
  TO authenticated
  USING (
    bucket_id = 'reward-proofs'
    AND (storage.foldername(name))[1] = 'payout_proofs'
    AND EXISTS (
      SELECT 1
        FROM public.users u
       WHERE (u.id = auth.uid() OR u.uid = auth.uid()::text)
         AND (
           lower(coalesce(u.role, '')) IN ('admin', 'super_admin', 'superadmin', 'owner')
           OR coalesce(u.is_admin, false) = true
         )
    )
  );
