-- Trip Mode (horizon#22), phase 3a: trip setup offers (vacation days in Spect, habit skips in Orbit).
-- Applied to the family project (ihvljgwfslxorxsorzpi) by the orchestrator. Tested inside
-- a rolled-back transaction by supabase/tests/trip_setup_items_probe.sql. The traveller rule is replaced by
-- 20261224110000_horizon_trip_setup_traveller_rule.sql.
-- One ledger row per thing the offer created (so it can be undone safely) plus one decision row per
-- (user, trip, target) recording accepted / declined. No free-text column. RLS is own-row.
-- The functions are SECURITY INVOKER on purpose: every write below goes through the caller's own RLS.

create table if not exists public.fam_trip_setup_items (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  trip_id uuid not null references public.fam_trips(id) on delete cascade,
  target text not null check (target in ('spect_vacation', 'orbit_habit_skip')),
  day date,                                   -- null = the decision row
  habit_id uuid references public.tm_habits(id) on delete cascade,
  target_row_id uuid,                         -- the work_days / tm_habit_completions row this created
  from_day date,
  to_day date,
  outcome text not null check (outcome in ('accepted', 'declined', 'created', 'undone', 'changed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint fam_trip_setup_items_unique unique nulls not distinct (user_id, trip_id, target, day, habit_id),
  constraint fam_trip_setup_items_decision_shape check ((day is null) = (outcome in ('accepted', 'declined')))
);

create index if not exists fam_trip_setup_items_user_trip_idx on public.fam_trip_setup_items (user_id, trip_id);

alter table public.fam_trip_setup_items enable row level security;

create policy fam_trip_setup_items_select_own on public.fam_trip_setup_items
  for select to authenticated using (user_id = (select auth.uid()));

create policy fam_trip_setup_items_insert_own on public.fam_trip_setup_items
  for insert to authenticated
  with check (user_id = (select auth.uid())
    and exists (select 1 from public.fam_trips t where t.id = trip_id and t.family_id = public.fam_current_family_id()));

create policy fam_trip_setup_items_update_own on public.fam_trip_setup_items
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid())
    and exists (select 1 from public.fam_trips t where t.id = trip_id and t.family_id = public.fam_current_family_id()));

create policy fam_trip_setup_items_delete_own on public.fam_trip_setup_items
  for delete to authenticated using (user_id = (select auth.uid()));

create trigger fam_trip_setup_items_updated_at before update on public.fam_trip_setup_items
  for each row execute function public.fam_set_updated_at();

grant select, insert, update, delete on public.fam_trip_setup_items to authenticated;
revoke all on public.fam_trip_setup_items from anon, public;
revoke truncate, references, trigger on public.fam_trip_setup_items from authenticated;

-- 1) Vacation days in Spect (work_days). Weekdays only, from a week before departure to the return.
--    Never overwrites an existing work_days row. Returns {created, existing} (+ refused: true when the
--    trip is not the caller's to set up: not visible, archived, undated, or the caller is not a traveller).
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
  v_created int := 0;
  v_valid int := 0;
begin
  select * into v_trip from public.fam_trips
   where id = p_trip_id and family_id = public.fam_current_family_id() and not archived;
  if not found or v_trip.depart_date is null then
    return jsonb_build_object('created', 0, 'existing', 0, 'refused', true);
  end if;
  select name into v_me from public.people where user_id = auth.uid() limit 1;
  if v_me is null or not exists (
    select 1 from unnest(coalesce(v_trip.travelers, '{}'::text[])) t
     where lower(btrim(t)) = lower(btrim(v_me))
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

-- 2) Habit skips in Orbit (tm_habit_completions value 0, skipped true). p_items = [{habit_id, day}].
--    Only the caller's own unarchived habits that are NOT active routine steps (the same test as
--    od_routine_completion_guard). A child caller gets created 0, never an exception. Never overwrites
--    an existing completion.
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
  select name into v_me from public.people where user_id = auth.uid() limit 1;
  if v_me is null or not exists (
    select 1 from unnest(coalesce(v_trip.travelers, '{}'::text[])) t
     where lower(btrim(t)) = lower(btrim(v_me))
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

-- 4) Trim: undo only the ledger 'created' rows whose day is OUTSIDE [p_keep_from, p_keep_to]
--    (dates changed, or she came home early). A row is deleted only while it is still exactly what we
--    created; an edited one is kept and marked 'changed'; one already gone is marked 'undone'.
--    A null bound means nothing is kept, so fam_trip_setup_undo is trim with no kept range.
create or replace function public.fam_trip_setup_trim(
  p_trip_id uuid, p_target text, p_keep_from date, p_keep_to date
) returns jsonb
language plpgsql
security invoker
set search_path = public
as $$
declare
  r record;
  v_undone int := 0;
  v_changed int := 0;
  v_deleted int;
  v_exists boolean;
begin
  if p_target not in ('spect_vacation', 'orbit_habit_skip') then
    return jsonb_build_object('undone', 0, 'changed', 0);
  end if;
  for r in
    select id, target_row_id from public.fam_trip_setup_items
     where user_id = auth.uid() and trip_id = p_trip_id and target = p_target
       and outcome = 'created' and day is not null
       and not (p_keep_from is not null and p_keep_to is not null and day between p_keep_from and p_keep_to)
  loop
    v_deleted := 0;
    v_exists := false;
    begin
      if p_target = 'spect_vacation' then
        delete from public.work_days
         where id = r.target_row_id and user_id = auth.uid()
           and day_type = 'day_off' and leave_type = 'vacation' and hours = 8 and notes is null;
        get diagnostics v_deleted = row_count;
        if v_deleted = 0 then
          select exists (select 1 from public.work_days where id = r.target_row_id and user_id = auth.uid()) into v_exists;
        end if;
      else
        delete from public.tm_habit_completions
         where id = r.target_row_id and user_id = auth.uid() and skipped and value = 0;
        get diagnostics v_deleted = row_count;
        if v_deleted = 0 then
          select exists (select 1 from public.tm_habit_completions where id = r.target_row_id and user_id = auth.uid()) into v_exists;
        end if;
      end if;
    exception when insufficient_privilege then
      -- e.g. the habit became a routine step since: leave the row alone and call it changed.
      v_deleted := 0;
      v_exists := true;
    end;
    if v_deleted = 0 and v_exists then
      update public.fam_trip_setup_items set outcome = 'changed' where id = r.id;
      v_changed := v_changed + 1;
    else
      update public.fam_trip_setup_items set outcome = 'undone' where id = r.id;
      v_undone := v_undone + 1;
    end if;
  end loop;
  return jsonb_build_object('undone', v_undone, 'changed', v_changed);
end;
$$;

-- 3) Undo everything one offer created for a trip.
create or replace function public.fam_trip_setup_undo(p_trip_id uuid, p_target text)
returns jsonb
language sql
security invoker
set search_path = public
as $$
  select public.fam_trip_setup_trim(p_trip_id, p_target, null, null);
$$;

revoke execute on function public.fam_trip_setup_add_vacation(uuid, date[], date, date) from public, anon;
revoke execute on function public.fam_trip_setup_skip_habits(uuid, jsonb, date, date) from public, anon;
revoke execute on function public.fam_trip_setup_trim(uuid, text, date, date) from public, anon;
revoke execute on function public.fam_trip_setup_undo(uuid, text) from public, anon;
grant execute on function public.fam_trip_setup_add_vacation(uuid, date[], date, date) to authenticated;
grant execute on function public.fam_trip_setup_skip_habits(uuid, jsonb, date, date) to authenticated;
grant execute on function public.fam_trip_setup_trim(uuid, text, date, date) to authenticated;
grant execute on function public.fam_trip_setup_undo(uuid, text) to authenticated;
