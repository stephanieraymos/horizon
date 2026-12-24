-- Trip Mode (horizon#22), phase 3b fix: the traveller check inside the two add functions now mirrors
-- AppShellKit TripModeTraveller.swift + TripModeReader.swift exactly (the first version only looked at
-- fam_trips.travelers by public.people name, so an attendee-only traveller was refused and a declined
-- attendee whose name sits in travelers was allowed). Rules, in order:
--   member id + name come from fam_family_members where user_id = auth.uid() (none = refused);
--   "mine" = fam_trip_attendees rows of the trip with member_id = me, or member_id null and the same name
--   (trimmed, case-insensitive);
--   any of mine declined = refused; else a non-declined row of mine, or my name in travelers = allowed.
-- Only these two functions are replaced; SECURITY INVOKER, search_path, grants and behaviour are otherwise
-- unchanged. Applied to the family project 2026-12-24; tested by supabase/tests/trip_setup_items_probe.sql.

create or replace function public.fam_trip_setup_add_vacation(
  p_trip_id uuid, p_days date[], p_from date, p_to date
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

  with cand as (
    select distinct d
      from unnest(coalesce(p_days, '{}'::date[])) d
     where extract(isodow from d) between 1 and 5
       and d >= v_trip.depart_date - 7
       and d <= coalesce(v_trip.return_date, v_trip.depart_date)
  ), counted as (
    select count(*) n from cand
  ), ins as (
    insert into public.work_days (user_id, date, day_type, leave_type, hours, notes)
    select auth.uid(), d, 'day_off', 'vacation', 8, null from cand
    on conflict (user_id, date) do nothing
    returning id, date
  ), led as (
    insert into public.fam_trip_setup_items (user_id, trip_id, target, day, target_row_id, from_day, to_day, outcome)
    select auth.uid(), p_trip_id, 'spect_vacation', date, id, p_from, p_to, 'created' from ins
    on conflict (user_id, trip_id, target, day, habit_id) do update
      set outcome = 'created', target_row_id = excluded.target_row_id,
          from_day = excluded.from_day, to_day = excluded.to_day
    returning 1
  )
  select (select count(*) from led), (select n from counted) into v_created, v_valid;

  insert into public.fam_trip_setup_items (user_id, trip_id, target, day, from_day, to_day, outcome)
  values (auth.uid(), p_trip_id, 'spect_vacation', null, p_from, p_to, 'accepted')
  on conflict (user_id, trip_id, target, day, habit_id) do update
    set outcome = 'accepted',
        from_day = least(public.fam_trip_setup_items.from_day, excluded.from_day),
        to_day = greatest(public.fam_trip_setup_items.to_day, excluded.to_day);

  return jsonb_build_object('created', v_created, 'existing', greatest(v_valid - v_created, 0));
end;
$$;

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
begin
  if public.tm_points_caller_is_child() then
    return jsonb_build_object('created', 0, 'existing', 0, 'refused', true);
  end if;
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

  return jsonb_build_object('created', v_created, 'existing', greatest(v_valid - v_created, 0));
end;
$$;

revoke execute on function public.fam_trip_setup_add_vacation(uuid, date[], date, date) from public, anon;
revoke execute on function public.fam_trip_setup_skip_habits(uuid, jsonb, date, date) from public, anon;
grant execute on function public.fam_trip_setup_add_vacation(uuid, date[], date, date) to authenticated;
grant execute on function public.fam_trip_setup_skip_habits(uuid, jsonb, date, date) to authenticated;
