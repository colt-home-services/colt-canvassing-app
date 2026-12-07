-- Undo for the house status buttons (Mark Knocked / Answered / Signed Up).
--
-- house_events has no DELETE policy, so undo goes through SECURITY DEFINER
-- RPCs with narrow rules:
--   * a user can only undo their OWN events;
--   * only events from the current New York work date, so days managers may
--     already have exported for payroll are never changed retroactively;
--   * each call undoes only the most recent matching event.
--
-- The event row is deleted (not soft-deleted) so every view and dashboard
-- query that reads house_events (v_performance_daily, v_knocks,
-- v_user_knock_dates, v_payroll_daily, manager dashboard ZIP filters, route
-- map) stops counting it with no further changes. A full copy is kept in
-- house_events_undone for auditing.
--
-- After the delete, the houses snapshot for that status is recomputed from the
-- remaining events, so the flag stays true if another tap (by anyone) still
-- exists. Snapshot *_time columns are timestamp without time zone holding UTC
-- wall-clock time (that is what the app writes), hence AT TIME ZONE 'UTC'.

CREATE TABLE IF NOT EXISTS public.house_events_undone (
  id bigint PRIMARY KEY,               -- original house_events.id
  address text NOT NULL,
  event_type text NOT NULL,
  created_at timestamptz NOT NULL,     -- original tap time
  user_id uuid,
  user_email text,
  notes text,
  lat double precision,
  lon double precision,
  accuracy_m double precision,
  geo_source text,
  geo_error text,
  distance_m double precision,
  undone_at timestamptz NOT NULL DEFAULT now(),
  undone_by uuid NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_house_events_undone_undone_at
  ON public.house_events_undone (undone_at);

ALTER TABLE public.house_events_undone ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.house_events_undone TO authenticated;

-- Managers can review undone taps. Writes happen only inside undo_house_event.
DROP POLICY IF EXISTS "manager read undone events" ON public.house_events_undone;
CREATE POLICY "manager read undone events"
  ON public.house_events_undone
  FOR SELECT TO authenticated
  USING (public.is_manager());

-- Which statuses the caller can undo on this house right now. The app uses
-- this to decide where to show "Undo", so it uses the same rules as
-- undo_house_event below.
CREATE OR REPLACE FUNCTION public.get_undoable_house_event_types(p_address text)
 RETURNS SETOF text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select distinct e.event_type
  from public.house_events e
  where e.address = p_address
    and e.user_id = auth.uid()
    and e.event_type in ('knocked', 'answered', 'signed_up')
    and (e.created_at at time zone 'America/New_York')::date
        = (now() at time zone 'America/New_York')::date;
$function$;

CREATE OR REPLACE FUNCTION public.undo_house_event(
  p_address text,
  p_event_type text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_actor uuid := auth.uid();
  v_event public.house_events;
  v_latest public.house_events;
  v_has_remaining boolean;
  v_time timestamp;
  v_user text;
begin
  if v_actor is null then
    raise exception 'not authenticated';
  end if;

  if p_event_type is null
     or p_event_type not in ('knocked', 'answered', 'signed_up') then
    raise exception 'invalid event type: %', p_event_type;
  end if;

  -- Serialize concurrent undos on the same house.
  perform 1 from public.houses where address = p_address for update;
  if not found then
    raise exception 'house not found';
  end if;

  select * into v_event
  from public.house_events e
  where e.address = p_address
    and e.event_type = p_event_type
    and e.user_id = v_actor
    and (e.created_at at time zone 'America/New_York')::date
        = (now() at time zone 'America/New_York')::date
  order by e.created_at desc, e.id desc
  limit 1
  for update;

  if not found then
    raise exception 'Nothing to undo. You can only undo your own taps from today.';
  end if;

  insert into public.house_events_undone (
    id, address, event_type, created_at, user_id, user_email, notes,
    lat, lon, accuracy_m, geo_source, geo_error, distance_m,
    undone_at, undone_by
  ) values (
    v_event.id, v_event.address, v_event.event_type, v_event.created_at,
    v_event.user_id, v_event.user_email, v_event.notes,
    v_event.lat, v_event.lon, v_event.accuracy_m, v_event.geo_source,
    v_event.geo_error, v_event.distance_m,
    now(), v_actor
  );

  delete from public.house_events where id = v_event.id;

  -- Recompute the snapshot for this status from what is left.
  select * into v_latest
  from public.house_events e
  where e.address = p_address
    and e.event_type = p_event_type
  order by e.created_at desc, e.id desc
  limit 1;

  v_has_remaining := found;
  v_time := case when v_has_remaining
                 then v_latest.created_at at time zone 'UTC' end;
  v_user := case when v_has_remaining
                 then coalesce(v_latest.user_email, v_latest.user_id::text) end;

  if p_event_type = 'knocked' then
    update public.houses
      set knocked = v_has_remaining, knocked_time = v_time, knocked_user = v_user
      where address = p_address;
  elsif p_event_type = 'answered' then
    update public.houses
      set answered = v_has_remaining, answered_time = v_time, answered_user = v_user
      where address = p_address;
  else
    update public.houses
      set signed_up = v_has_remaining, signed_up_time = v_time, signed_up_user = v_user
      where address = p_address;
  end if;
end;
$function$;

REVOKE ALL ON FUNCTION public.get_undoable_house_event_types(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.undo_house_event(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_undoable_house_event_types(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.undo_house_event(text, text) TO authenticated;
