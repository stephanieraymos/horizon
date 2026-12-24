-- Trip Mode (horizon#22), phase 3c: a CHILD account may be offered, for TODAY only, to skip their own habits
-- while the family is away. Only fam_trip_setup_skip_habits is replaced; it keeps the traveller-rule body of
-- 20261224110000 (SECURITY INVOKER, search_path, revoke/grant). A child caller is allowed only when:
--   p_items holds exactly ONE distinct day (the caller's "today" as the device sent it; never current_date,
--   the server is UTC), that day is inside [depart-7 .. return] like adults, the traveller rule passes, and
--   every habit is the child's own (the existing join on h.user_id = auth.uid()).
-- More than one distinct day, no day, or a day outside the trip from a child => refused:true.
-- The RESTRICTIVE policies tm_habit_completions_child_ins/_upd (CURRENT_DATE-7..+1, own user, own habit) still
-- apply because the function is INVOKER; a child whose insert trips one gets refused:true (the whole write is
-- rolled back by the inner block), adults keep the old behaviour (the error is re-raised).
-- A child can undo/trim: fam_trip_setup_trim deletes through the PERMISSIVE "owner" ALL policy on
-- tm_habit_completions (user_id = auth.uid()); there is no child DELETE restriction, and it already catches
-- insufficient_privilege. Skipped rows award no points (tm_points_on_habit_completion), so nothing is claimed.
-- Applied to the family project 2026-12-24; tested by supabase/tests/trip_setup_items_probe.sql (AC9).

create or replace function public.fam_trip_setup_skip_habits(
  p_trip_id uuid, p_items jsonb, p_from date, p_to date
) returns jsonb
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_trip public.fam_trips%rowtype;
  v_me text;
  v_mid uuid;
  v_nm text;
  v_created int := 0;
  v_valid int := 0;
  v_child boolean := public.tm_points_caller_is_child();
  v_days int;
  v_day date;
begin
  select * into v_trip from public.fam_trips
   where id = p_trip_id and family_id = public.fam_current_family_id() and not archived;
  if not found or v_trip.depart_date is null then
    return jsonb_build_object('created', 0, 'existing', 0, 'refused', true);
  end if;
  -- Traveller rule: the same as AppShellKit TripModeTraveller + TripModeReader (member row by user_id;
  -- "mine" = attendee rows by member_id, or by name where member_id is null).
  select id, name into v_mid, v_me from public.fam_family_members where user_id = auth.uid() limit 1;
  if v_mid is null then
    return jsonb_build_object('created', 0, 'existing', 0, 'refused', true);
  end if;
  v_nm := lower(btrim(coalesce(v_me, '')));
  if exists (
    select 1 from public.fam_trip_attendees a
     where a.trip_id = p_trip_id and a.status = 'declined'
       and (a.member_id = v_mid
            or (a.member_id is null and v_nm <> '' and lower(btrim(coalesce(a.name, ''))) = v_nm))
  ) then
    return jsonb_build_object('created', 0, 'existing', 0, 'refused', true);
  end if;
  if not (
    exists (
      select 1 from public.fam_trip_attendees a
       where a.trip_id = p_trip_id and coalesce(a.status, '') <> 'declined'
         and (a.member_id = v_mid
              or (a.member_id is null and v_nm <> '' and lower(btrim(coalesce(a.name, ''))) = v_nm))
    )
    or (v_nm <> '' and exists (
      select 1 from unnest(coalesce(v_trip.travelers, '{}'::text[])) t where lower(btrim(t)) = v_nm
    ))
  ) then
    return jsonb_build_object('created', 0, 'existing', 0, 'refused', true);
  end if;

  if v_child then
    -- today only: exactly one distinct day, inside the trip window
    select count(distinct (e->>'day')::date), min((e->>'day')::date) into v_days, v_day
      from jsonb_array_elements(case when jsonb_typeof(p_items) = 'array' then p_items else '[]'::jsonb end) e;
    if v_days <> 1
       or v_day < v_trip.depart_date - 7
       or v_day > coalesce(v_trip.return_date, v_trip.depart_date) then
      return jsonb_build_object('created', 0, 'existing', 0, 'refused', true);
    end if;
  end if;

  begin
  with raw as (
    select (e->>'habit_id')::uuid habit_id, (e->>'day')::date d
      from jsonb_array_elements(case when jsonb_typeof(p_items) = 'array' then p_items else '[]'::jsonb end) e
  ), cand as (
    select distinct r.habit_id, r.d
      from raw r
      join public.tm_habits h on h.id = r.habit_id and h.user_id = auth.uid() and not h.is_archived
     where not exists (select 1 from public.od_routine_steps s where s.habit_id = r.habit_id and s.active)
       and r.d >= v_trip.depart_date - 7
       and r.d <= coalesce(v_trip.return_date, v_trip.depart_date)
  ), counted as (
    select count(*) n from cand
  ), ins as (
    insert into public.tm_habit_completions (habit_id, user_id, date, value, skipped)
    select habit_id, auth.uid(), d, 0, true from cand
    on conflict (habit_id, date) do nothing
    returning id, habit_id, date
  ), led as (
    insert into public.fam_trip_setup_items (user_id, trip_id, target, day, habit_id, target_row_id, from_day, to_day, outcome)
    select auth.uid(), p_trip_id, 'orbit_habit_skip', date, habit_id, id, p_from, p_to, 'created' from ins
    on conflict (user_id, trip_id, target, day, habit_id) do update
      set outcome = 'created', target_row_id = excluded.target_row_id,
          from_day = excluded.from_day, to_day = excluded.to_day
    returning 1
  )
  select (select count(*) from led), (select n from counted) into v_created, v_valid;

  insert into public.fam_trip_setup_items (user_id, trip_id, target, day, from_day, to_day, outcome)
  values (auth.uid(), p_trip_id, 'orbit_habit_skip', null, p_from, p_to, 'accepted')
  on conflict (user_id, trip_id, target, day, habit_id) do update
    set outcome = 'accepted',
        from_day = least(public.fam_trip_setup_items.from_day, excluded.from_day),
        to_day = greatest(public.fam_trip_setup_items.to_day, excluded.to_day);
  exception when insufficient_privilege then
    -- a child's insert outside the child RLS window: the block's writes are rolled back, say refused
    if v_child then
      return jsonb_build_object('created', 0, 'existing', 0, 'refused', true);
    end if;
    raise;
  end;

  return jsonb_build_object('created', v_created, 'existing', greatest(v_valid - v_created, 0));
end;
$$;

revoke execute on function public.fam_trip_setup_skip_habits(uuid, jsonb, date, date) from public, anon;
grant execute on function public.fam_trip_setup_skip_habits(uuid, jsonb, date, date) to authenticated;
