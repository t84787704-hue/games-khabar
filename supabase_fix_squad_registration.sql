-- ============================================================================
-- Games Khabar: Fix Squad (4v4) Tournament Registration P0001 ("<NULL>") Error
-- Safe, idempotent table/trigger/RPC migration for Supabase SQL Editor.
-- Leaves Solo registration untouched and fixes Squad registration & triggers.
-- ============================================================================

-- 1. Backfill any NULL/blank tournament status to 'upcoming' and enforce default
UPDATE public.tournaments
   SET status = 'upcoming'
 WHERE status IS NULL
    OR length(trim(status::text)) = 0;

ALTER TABLE public.tournaments
  ALTER COLUMN status SET DEFAULT 'upcoming';

-- 2. Inspect and drop any legacy broken BEFORE INSERT trigger on
--    public.tournament_registrations that raises "Registration closed! This tournament is ..."
--    (e.g., failing when status IS NULL or mis-mapping NEW.team_id vs NEW.tournament_id).
--    Unrelated triggers (such as notifications) are NOT touched.
DO $$
DECLARE
  v_trig record;
  v_func_src text;
BEGIN
  FOR v_trig IN
    SELECT t.tgname, t.tgfoid
      FROM pg_trigger t
      JOIN pg_class c ON c.oid = t.tgrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'tournament_registrations'
       AND NOT t.tgisinternal
  LOOP
    SELECT pg_get_functiondef(v_trig.tgfoid) INTO v_func_src;
    IF v_func_src ILIKE '%Registration closed! This tournament is%'
       OR v_trig.tgname = 'trg_guard_tournament_registration_open' THEN
      EXECUTE format(
        'DROP TRIGGER IF EXISTS %I ON public.tournament_registrations;',
        v_trig.tgname
      );
    END IF;
  END LOOP;
END $$;

-- 3. Install a clean, accurate BEFORE INSERT guard trigger on tournament_registrations
--    that ALWAYS looks up public.tournaments by NEW.tournament_id (never NEW.team_id)
--    and treats NULL/empty status safely as 'upcoming'.
CREATE OR REPLACE FUNCTION public.guard_tournament_registration_open()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_status text;
  v_found boolean := false;
BEGIN
  IF NEW.tournament_id IS NULL THEN
    RAISE EXCEPTION 'Invalid tournament_id for registration.'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT true,
         lower(coalesce(nullif(trim(t.status::text), ''), 'upcoming'))
    INTO v_found, v_status
    FROM public.tournaments t
   WHERE t.id::text = NEW.tournament_id::text
   LIMIT 1;

  IF NOT coalesce(v_found, false) THEN
    RAISE EXCEPTION 'Tournament not found for registration.'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_status IN ('completed', 'cancelled', 'canceled', 'closed', 'ended') THEN
    RAISE EXCEPTION 'Registration closed! This tournament is %', v_status
      USING ERRCODE = 'P0001';
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_tournament_registration_open
  ON public.tournament_registrations;
CREATE TRIGGER trg_guard_tournament_registration_open
  BEFORE INSERT ON public.tournament_registrations
  FOR EACH ROW
  EXECUTE FUNCTION public.guard_tournament_registration_open();

-- 4. Dedicated SECURITY DEFINER RPC for Squad tournament registration:
--    - Enforces authenticated caller (auth.uid())
--    - Verifies tournament exists and is open (heals NULL/blank status to 'upcoming')
--    - Verifies caller is the leader or an active member of p_team_id
--    - Prevents duplicate registration of the same team in the same tournament
--    - Inserts cleanly into public.tournament_registrations with valid tournament_id, team_id, leader_id
CREATE OR REPLACE FUNCTION public.register_squad_for_tournament(
  p_tournament_id text,
  p_team_id text,
  p_leader_id text DEFAULT NULL,
  p_slot_number integer DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_tourn_id text := trim(coalesce(p_tournament_id, ''));
  v_team_id text := trim(coalesce(p_team_id, ''));
  v_tourn_status text;
  v_tourn_found boolean := false;
  v_is_team_member boolean := false;
  v_already_registered boolean := false;
  v_has_slot_col boolean := false;
  v_has_leader_col boolean := false;
  v_has_user_col boolean := false;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required to register squad.'
      USING ERRCODE = '42501';
  END IF;

  IF v_tourn_id = '' THEN
    RAISE EXCEPTION 'Invalid tournament_id.'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_team_id = '' THEN
    RAISE EXCEPTION 'A valid squad/team is required to register.'
      USING ERRCODE = 'P0001';
  END IF;

  -- Verify tournament exists and heal NULL/empty status to 'upcoming'
  SELECT true,
         lower(coalesce(nullif(trim(t.status::text), ''), 'upcoming'))
    INTO v_tourn_found, v_tourn_status
    FROM public.tournaments t
   WHERE t.id::text = v_tourn_id
   LIMIT 1;

  IF NOT coalesce(v_tourn_found, false) THEN
    RAISE EXCEPTION 'This tournament is no longer available.'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_tourn_status IN ('completed', 'cancelled', 'canceled', 'closed', 'ended') THEN
    RAISE EXCEPTION 'Registration closed! This tournament is %', v_tourn_status
      USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.tournaments
     SET status = 'upcoming'
   WHERE id::text = v_tourn_id
     AND (status IS NULL OR length(trim(status::text)) = 0);

  -- Verify caller is leader or member of the team
  SELECT EXISTS (
    SELECT 1
      FROM public.teams tm
     WHERE tm.id::text = v_team_id
       AND tm.leader_id::text = v_uid::text
  ) OR EXISTS (
    SELECT 1
      FROM public.team_members mem
     WHERE mem.team_id::text = v_team_id
       AND mem.user_id::text = v_uid::text
  ) INTO v_is_team_member;

  IF NOT coalesce(v_is_team_member, false) THEN
    RAISE EXCEPTION 'Permission denied: You must be an active member or leader of this squad to register it.'
      USING ERRCODE = '42501';
  END IF;

  -- Prevent duplicate team registration in the same tournament
  SELECT EXISTS (
    SELECT 1
      FROM public.tournament_registrations tr
     WHERE tr.tournament_id::text = v_tourn_id
       AND tr.team_id::text = v_team_id
  ) INTO v_already_registered;

  IF coalesce(v_already_registered, false) THEN
    RETURN jsonb_build_object(
      'ok', true,
      'already_registered', true,
      'tournament_id', v_tourn_id,
      'team_id', v_team_id
    );
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'tournament_registrations' AND column_name = 'slot_number'
  ) INTO v_has_slot_col;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'tournament_registrations' AND column_name = 'leader_id'
  ) INTO v_has_leader_col;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'tournament_registrations' AND column_name = 'user_id'
  ) INTO v_has_user_col;

  IF v_has_leader_col AND v_has_slot_col AND p_slot_number IS NOT NULL THEN
    INSERT INTO public.tournament_registrations (tournament_id, team_id, leader_id, slot_number)
    SELECT t.id, tm.id, v_uid, p_slot_number
      FROM public.tournaments t
      JOIN public.teams tm ON tm.id::text = v_team_id
     WHERE t.id::text = v_tourn_id
     LIMIT 1;
  ELSIF v_has_leader_col THEN
    INSERT INTO public.tournament_registrations (tournament_id, team_id, leader_id)
    SELECT t.id, tm.id, v_uid
      FROM public.tournaments t
      JOIN public.teams tm ON tm.id::text = v_team_id
     WHERE t.id::text = v_tourn_id
     LIMIT 1;
  ELSIF v_has_user_col THEN
    INSERT INTO public.tournament_registrations (tournament_id, team_id, user_id)
    SELECT t.id, tm.id, v_uid
      FROM public.tournaments t
      JOIN public.teams tm ON tm.id::text = v_team_id
     WHERE t.id::text = v_tourn_id
     LIMIT 1;
  ELSE
    INSERT INTO public.tournament_registrations (tournament_id, team_id)
    SELECT t.id, tm.id
      FROM public.tournaments t
      JOIN public.teams tm ON tm.id::text = v_team_id
     WHERE t.id::text = v_tourn_id
     LIMIT 1;
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'already_registered', false,
    'tournament_id', v_tourn_id,
    'team_id', v_team_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.register_squad_for_tournament(text, text, text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.register_squad_for_tournament(text, text, text, integer) TO authenticated;
