-- Packing: "Shared" / "Each person" / one person, a quantity, and who ticked what.
--
-- One row per person stays the model. The copies of an "Each person" item share a pack_group:
--   pack_group set          = Each person (one row per traveller, ticked separately)
--   pack_group and member_id null = Shared (one row, one tick)
--   otherwise               = one person's item
-- Older Horizon, Carousel and Orbit builds never send the new columns, so their writes leave them alone.
--
-- The table's own policy (family admins only) is unchanged and covers the new columns. A child reads and ticks
-- through the three fam_horizon_my_packing* / fam_horizon_packing_tick functions, never the table.
-- No new table, so the only GRANTs are EXECUTE on the functions, at the end.
-- Rollback: _rollback/20261227190000_horizon_packing_each_quantity_ROLLBACK.sql

set local lock_timeout = '5s';

-- 1. Columns ------------------------------------------------------------------------------------------------------

alter table public.fam_trip_packing
  add column quantity smallint not null default 1,
  add column pack_group uuid,
  add column checked_by uuid references public.people(id) on delete set null,
  add column checked_at timestamptz,
  add constraint fam_trip_packing_quantity_range check (quantity between 1 and 99),
  add constraint fam_trip_packing_group_needs_member check (pack_group is null or member_id is not null);

create unique index fam_trip_packing_group_member_key
  on public.fam_trip_packing (pack_group, member_id) where pack_group is not null;

alter table public.fam_packing_template_items
  add column scope text not null default 'each',
  add column quantity smallint not null default 1,
  add constraint fam_packing_template_items_scope_check check (scope in ('shared', 'each')),
  add constraint fam_packing_template_items_quantity_range check (quantity between 1 and 99);

-- 2. Triggers -----------------------------------------------------------------------------------------------------

-- Renaming, reassigning or moving ONE copy (an older build, Carousel, Orbit) takes it out of its line; the other
-- copies are untouched. fam_horizon_packing_set edits whole lines and turns this off for its own transaction.
create function public.fam_trip_packing_detach_copy() returns trigger
language plpgsql set search_path = pg_catalog, public, pg_temp as $$
begin
  if coalesce(current_setting('fam_packing.group_edit', true), '') <> 'on' then
    new.pack_group := null;
  end if;
  return new;
end $$;

create trigger fam_trip_packing_detach_copy
  before update of item, member_id, trip_id on public.fam_trip_packing
  for each row when (old.pack_group is not null and
    (new.item is distinct from old.item or new.member_id is distinct from old.member_id
     or new.trip_id is distinct from old.trip_id))
  execute function public.fam_trip_packing_detach_copy();

-- Who ticked it and when: the current state, not a log, so an untick clears both. auth.uid() is the real caller
-- even inside SECURITY DEFINER functions and nested triggers, so every tick path is covered (a Horizon patch, the
-- Carousel function, the Orbit task mirror). A service write has no caller and leaves checked_by null.
-- Do not "restore the old stamp" when checked is unchanged: that would undo the foreign key's ON DELETE SET NULL.
create function public.fam_trip_packing_stamp_check() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
begin
  new.checked_by := case when new.checked then fam_my_member_id() end;
  new.checked_at := case when new.checked then now() end;
  return new;
end $$;

create trigger fam_trip_packing_stamp_ins before insert on public.fam_trip_packing
  for each row when (new.checked) execute function public.fam_trip_packing_stamp_check();
create trigger fam_trip_packing_stamp_upd before update on public.fam_trip_packing
  for each row when (old.checked is distinct from new.checked)
  execute function public.fam_trip_packing_stamp_check();

-- 3. Whole-line edits (admins) ------------------------------------------------------------------------------------

-- Private. Deletes packing rows and their Orbit tasks; returns the number of tasks deleted.
create function public.fam_horizon__packing_drop(p_ids uuid[]) returns int
language plpgsql set search_path = pg_catalog, public, pg_temp as $$
declare n int;
begin
  if exists (select 1 from tm_task_trip_mirror m join tm_task_trip_mirror o on o.task_id = m.task_id
              where m.target = 'packing' and m.horizon_id = any (p_ids) and o.target <> 'packing') then
    raise exception 'task_has_other_trip_rows' using errcode = 'P0001';
  end if;
  delete from tm_tasks t using tm_task_trip_mirror m
   where m.task_id = t.id and m.target = 'packing' and m.horizon_id = any (p_ids);
  get diagnostics n = row_count;
  delete from fam_trip_packing where id = any (p_ids);
  return n;
end $$;

-- Private. Gives a new or reassigned row the right Orbit task: the old owner's task goes, the same owner's task moves
-- to the right list, and a missing one is created when p_create. A missing or ambiguous family Packing list must not
-- fail the save, so the row then simply has no task.
create function public.fam_horizon__packing_place_task(p_id uuid, p_create boolean) returns void
language plpgsql set search_path = pg_catalog, public, pg_temp as $$
declare r fam_trip_packing; v_owner uuid; v_list uuid;
begin
  select * into r from fam_trip_packing where id = p_id;
  if exists (select 1 from tm_task_trip_mirror m join tm_task_trip_mirror o on o.task_id = m.task_id
              where m.target = 'packing' and m.horizon_id = r.id and o.target <> 'packing') then
    raise exception 'task_has_other_trip_rows' using errcode = 'P0001';
  end if;
  begin
    select o.owner_id, o.list_id into v_owner, v_list from fam_carousel__packing_owner(r.trip_id, r.member_id) o;
  exception when others then
    if sqlerrm not in ('family_packing_list_missing', 'family_packing_list_ambiguous') then raise; end if;
    v_owner := null; v_list := null;
  end;
  delete from tm_tasks t using tm_task_trip_mirror m
   where m.task_id = t.id and m.target = 'packing' and m.horizon_id = r.id and t.user_id is distinct from v_owner;
  if v_owner is null then return; end if;
  update tm_tasks t set list_id = v_list from tm_task_trip_mirror m
   where m.task_id = t.id and m.target = 'packing' and m.horizon_id = r.id and t.list_id is distinct from v_list;
  if p_create then perform fam_carousel__create_packing_task(r.id, null); end if;
end $$;

-- Rewrites one packing line: p_scope 'shared' (one row for the group), 'each' (one linked copy per p_members) or
-- 'one' (p_members holds exactly that person). p_ids are the rows being edited or merged; the other copies of a line
-- they belong to are included. One transaction, and safe to repeat: ids already deleted are ignored while one remains.
--   each:   existing copies keep their tick, missing ones are added unticked, unlisted people's copies are deleted.
--   shared: one row stays (with an Orbit task if any has one, then the oldest), ticked if any copy was.
create function public.fam_horizon_packing_set(p_ids uuid[], p_scope text, p_members uuid[], p_item text,
                                               p_category text, p_quantity int)
returns setof public.fam_trip_packing
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare
  v_family uuid;
  v_item text := btrim(coalesce(p_item, ''));
  v_cat text := nullif(btrim(coalesce(p_category, '')), '');
  v_members uuid[]; v_trip uuid; v_trips int; v_live boolean;
  v_ids uuid[]; v_keep uuid[]; v_moved uuid[] := '{}'; v_retick uuid[] := '{}';
  v_group uuid; v_row uuid; v_any boolean; v_was_member uuid; v_was_checked boolean; v_due date; v_sort int;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = 'P0001'; end if;
  if not coalesce(fam_is_admin(), false) then
    raise exception 'only admins can edit packing' using errcode = 'P0001';
  end if;
  if coalesce(cardinality(p_ids), 0) not between 1 and 200 then
    raise exception 'invalid_ids' using errcode = '22023';
  end if;
  if p_scope is null or p_scope not in ('shared', 'each', 'one') then
    raise exception 'invalid_scope' using errcode = '22023';
  end if;
  if v_item = '' or char_length(v_item) > 200 then raise exception 'invalid_item' using errcode = '22023'; end if;
  if char_length(v_cat) > 60 then raise exception 'invalid_category' using errcode = '22023'; end if;
  if p_quantity is null or p_quantity not between 1 and 99 then
    raise exception 'invalid_quantity' using errcode = '22023';
  end if;
  select coalesce(array_agg(s.m order by s.o), '{}') into v_members
    from (select u.m, min(u.o) o from unnest(p_members) with ordinality u(m, o) where u.m is not null group by u.m) s;
  if (p_scope = 'each' and cardinality(v_members) not between 1 and 50)
     or (p_scope = 'one' and cardinality(v_members) <> 1) then
    raise exception 'invalid_members' using errcode = '22023';
  end if;

  v_family := fam_current_family_id();
  select count(distinct p.trip_id), (array_agg(p.trip_id))[1] into v_trips, v_trip
    from fam_trip_packing p join fam_trips t on t.id = p.trip_id
   where p.id = any (p_ids) and t.family_id = v_family;
  if v_trips = 0 then raise exception 'packing_item_not_found' using errcode = 'P0002'; end if;
  if v_trips > 1 then raise exception 'more_than_one_trip' using errcode = '22023'; end if;

  -- One line edit per trip at a time, then lock the rows and read them again.
  perform pg_advisory_xact_lock(hashtextextended('fam_horizon_packing:' || v_trip::text, 0));
  select array_agg(s.id) into v_ids from (
    select p.id from fam_trip_packing p
     where p.trip_id = v_trip
       and (p.id = any (p_ids)
            or p.pack_group in (select g.pack_group from fam_trip_packing g
                                 where g.id = any (p_ids) and g.pack_group is not null))
     order by p.id for update) s;
  if v_ids is null then raise exception 'packing_item_not_found' using errcode = 'P0002'; end if;

  if exists (select 1 from unnest(v_ids) i(id) where fam_carousel__packing_is_recurring(i.id)) then
    raise exception 'recurring_task' using errcode = 'P0001';
  end if;
  -- Someone already on this line may stay on it even if they have left the trip.
  if p_scope <> 'shared' and exists (
       select 1 from unnest(v_members) u(m)
        where not exists (select 1 from fam_trip_packing p where p.id = any (v_ids) and p.member_id = u.m)
          and not fam_carousel__is_traveler(v_trip, u.m)) then
    raise exception 'not_a_traveler' using errcode = '22023';
  end if;
  select not t.archived and (t.return_date is null
                             or t.return_date >= (now() at time zone 'America/Los_Angeles')::date)
    into v_live from fam_trips t where t.id = v_trip;

  perform set_config('fam_packing.group_edit', 'on', true);

  if p_scope = 'each' then
    select p.pack_group into v_group from fam_trip_packing p
     where p.id = any (v_ids) and p.pack_group is not null
     group by p.pack_group order by count(*) desc, min(p.created_at), p.pack_group limit 1;
    v_group := coalesce(v_group, gen_random_uuid());
    select p.due_on, p.sort into v_due, v_sort from fam_trip_packing p
     where p.id = any (v_ids) order by p.created_at, p.id limit 1;

    -- One row per listed person. If they had two, either tick counts.
    select coalesce(array_agg(k.id), '{}') into v_keep from (
      select distinct on (p.member_id) p.id from fam_trip_packing p
       where p.id = any (v_ids) and p.member_id = any (v_members)
       order by p.member_id, coalesce(p.pack_group = v_group, false) desc,
                exists (select 1 from tm_task_trip_mirror m where m.target = 'packing' and m.horizon_id = p.id) desc,
                p.created_at, p.id) k;
    select coalesce(array_agg(k.id), '{}') into v_retick from fam_trip_packing k
     where k.id = any (v_keep) and not k.checked
       and exists (select 1 from fam_trip_packing d
                    where d.id = any (v_ids) and d.member_id = k.member_id and d.checked);

    -- Nothing to keep (a Shared item, or everyone was swapped): hand one row to the first person, unticked, so the
    -- id the caller holds still exists if it repeats the call.
    if cardinality(v_keep) = 0 then
      select p.id into v_row from fam_trip_packing p where p.id = any (v_ids) order by p.created_at, p.id limit 1;
      v_keep := array[v_row]; v_moved := v_keep;
    end if;

    perform fam_horizon__packing_drop(array(select unnest(v_ids) except select unnest(v_keep)));
    update fam_trip_packing p
       set item = v_item, category = v_cat, quantity = p_quantity, pack_group = v_group,
           member_id = case when p.id = any (v_moved) then v_members[1] else p.member_id end,
           checked = case when p.id = any (v_moved) then false else p.checked or p.id = any (v_retick) end
     where p.id = any (v_keep);
    with added as (
      insert into fam_trip_packing (trip_id, member_id, item, category, quantity, pack_group, due_on, sort)
      select v_trip, u.m, v_item, v_cat, p_quantity, v_group, v_due, v_sort
        from unnest(v_members) with ordinality u(m, o)
       where not exists (select 1 from fam_trip_packing p where p.pack_group = v_group and p.member_id = u.m)
       order by u.o
      returning id)
    select v_moved || coalesce(array_agg(a.id), '{}') into v_moved from added a;
    v_keep := array(select unnest(v_keep) union select unnest(v_moved));
  else
    select p.id, p.member_id, p.checked into v_row, v_was_member, v_was_checked from fam_trip_packing p
     where p.id = any (v_ids)
     order by case when p_scope = 'one' then coalesce(p.member_id = v_members[1], false) end desc,
              exists (select 1 from tm_task_trip_mirror m where m.target = 'packing' and m.horizon_id = p.id) desc,
              p.created_at, p.id
     limit 1;
    if p_scope = 'shared' then
      select bool_or(p.checked) into v_any from fam_trip_packing p where p.id = any (v_ids);
    else
      -- Theirs: any of their own copies. Someone else's single item keeps its tick when it changes hands (as today);
      -- picked out of several people's copies, it starts unticked.
      select bool_or(p.checked) into v_any from fam_trip_packing p
       where p.id = any (v_ids) and p.member_id = v_members[1];
      v_any := coalesce(v_any, v_was_checked and cardinality(v_ids) = 1);
    end if;
    v_keep := array[v_row];
    perform fam_horizon__packing_drop(array(select unnest(v_ids) except select unnest(v_keep)));
    update fam_trip_packing
       set item = v_item, category = v_cat, quantity = p_quantity, pack_group = null, checked = v_any,
           member_id = case when p_scope = 'one' then v_members[1] end
     where id = v_row;
    if v_was_member is distinct from (case when p_scope = 'one' then v_members[1] end) then v_moved := v_keep; end if;
    if v_was_checked is distinct from v_any then v_retick := v_keep; end if;
  end if;

  perform set_config('fam_packing.group_edit', '', true);

  foreach v_row in array v_moved loop
    perform fam_horizon__packing_place_task(v_row, v_live);
  end loop;
  update tm_tasks t set title = v_item from tm_task_trip_mirror m
   where m.task_id = t.id and m.target = 'packing' and m.horizon_id = any (v_keep) and t.title is distinct from v_item;
  -- Only rows whose tick this call changed, so an unrelated edit never finishes or reopens a task.
  update tm_tasks t
     set status = case when p.checked then 'done' else 'todo' end,
         completed_at = case when p.checked then now() end
    from tm_task_trip_mirror m join fam_trip_packing p on p.id = m.horizon_id
   where m.task_id = t.id and m.target = 'packing' and p.id = any (v_moved || v_retick)
     and case when p.checked then t.status <> 'done' else t.status = 'done' end;

  return query select p.* from fam_trip_packing p where p.id = any (v_keep) order by p.created_at, p.id;
end $$;

-- Deletes exactly these rows (one item, or every copy of a line) and their Orbit tasks. Safe to repeat.
create function public.fam_horizon_packing_delete(p_ids uuid[]) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_ids uuid[]; v_tasks int := 0;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = 'P0001'; end if;
  if not coalesce(fam_is_admin(), false) then
    raise exception 'only admins can edit packing' using errcode = 'P0001';
  end if;
  if coalesce(cardinality(p_ids), 0) not between 1 and 200 then
    raise exception 'invalid_ids' using errcode = '22023';
  end if;
  select coalesce(array_agg(s.id), '{}') into v_ids from (
    select p.id from fam_trip_packing p join fam_trips t on t.id = p.trip_id
     where p.id = any (p_ids) and t.family_id = fam_current_family_id()
     order by p.id for update of p) s;
  if exists (select 1 from unnest(v_ids) i(id) where fam_carousel__packing_is_recurring(i.id)) then
    raise exception 'recurring_task' using errcode = 'P0001';
  end if;
  if cardinality(v_ids) > 0 then v_tasks := fam_horizon__packing_drop(v_ids); end if;
  return jsonb_build_object('deleted', cardinality(v_ids), 'tasks_deleted', v_tasks);
end $$;

-- 4. A family member's own view (a child included) ---------------------------------------------------------------

-- Trips the caller is on that have packing and have not ended. No budget, notes or bookings.
create function public.fam_horizon_my_packing_trips()
returns table (id uuid, name text, depart_date date, return_date date,
               cover_photo_url text, cover_focus_x double precision, cover_focus_y double precision,
               total int, packed int, mine_total int, mine_packed int)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select t.id, t.name, t.depart_date, t.return_date,
         t.cover_photo_url, t.cover_focus_x::double precision, t.cover_focus_y::double precision,
         count(*)::int, (count(*) filter (where p.checked))::int,
         (count(*) filter (where p.member_id = me.id))::int,
         (count(*) filter (where p.member_id = me.id and p.checked))::int
    from people me
    join fam_trips t on t.family_id = me.family_id and not t.archived
    join fam_trip_packing p on p.trip_id = t.id
   where me.user_id = auth.uid() and not me.archived
     and fam_carousel__is_traveler(t.id, me.id)
     and (coalesce(t.return_date, t.depart_date) is null
          or coalesce(t.return_date, t.depart_date) >= (now() at time zone 'America/Los_Angeles')::date)
   group by t.id
   order by t.depart_date nulls last, t.name, t.id
   limit 50
$$;

create function public.fam_horizon_my_packing(p_trip uuid)
returns table (id uuid, item text, category text, icon text, quantity smallint, pack_group uuid,
               member_id uuid, member_name text, member_avatar text,
               checked boolean, is_mine boolean, ticked_by_me boolean)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $$
  select p.id, p.item, p.category, c.icon, p.quantity, p.pack_group,
         p.member_id, split_part(m.name, ' ', 1), m.avatar_url,
         p.checked, coalesce(p.member_id = me.id, false), coalesce(p.checked_by = me.id, false)
    from people me
    join fam_trips t on t.id = p_trip and t.family_id = me.family_id and not t.archived
    join fam_trip_packing p on p.trip_id = t.id
    left join people m on m.id = p.member_id
    left join lateral (select k.icon from fam_packing_categories k
                        where k.family_id = t.family_id and lower(k.name) = lower(p.category)
                        order by k.sort limit 1) c on true
   where me.user_id = auth.uid() and not me.archived
     and fam_carousel__is_traveler(t.id, me.id)
   order by lower(p.item), p.id
   limit 1000
$$;

-- Ticks one of the caller's OWN items (never a Shared one) and finishes or reopens their Orbit task with it.
create function public.fam_horizon_packing_tick(p_id uuid, p_checked boolean)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $$
declare v_me uuid := fam_my_member_id(); r fam_trip_packing;
begin
  if auth.uid() is null then raise exception 'not_authenticated' using errcode = 'P0001'; end if;
  if p_checked is null then raise exception 'invalid_checked' using errcode = '22023'; end if;
  select p.* into r from fam_trip_packing p join fam_trips t on t.id = p.trip_id
   where p.id = p_id and p.member_id = v_me and t.family_id = fam_current_family_id()
     and not t.archived and fam_carousel__is_traveler(p.trip_id, v_me)
   for update of p;
  if not found then raise exception 'not_your_item' using errcode = '42501'; end if;
  if fam_carousel__packing_is_recurring(r.id) then
    raise exception 'recurring_task' using errcode = 'P0001';
  end if;
  update fam_trip_packing set checked = p_checked
   where id = r.id and checked is distinct from p_checked;
  update tm_tasks t set status = case when p_checked then 'done' else 'todo' end,
                        completed_at = case when p_checked then now() end
    from tm_task_trip_mirror m
   where m.task_id = t.id and m.target = 'packing' and m.horizon_id = r.id
     and t.user_id = auth.uid()
     and case when p_checked then t.status <> 'done' else t.status = 'done' end;
  return jsonb_build_object('id', r.id, 'checked', p_checked);
end $$;

-- 5. Grants -------------------------------------------------------------------------------------------------------

revoke all on function public.fam_trip_packing_detach_copy(), public.fam_trip_packing_stamp_check(),
  public.fam_horizon__packing_drop(uuid[]), public.fam_horizon__packing_place_task(uuid, boolean)
  from public, anon, authenticated;
revoke all on function public.fam_horizon_packing_set(uuid[], text, uuid[], text, text, int),
  public.fam_horizon_packing_delete(uuid[]), public.fam_horizon_my_packing_trips(),
  public.fam_horizon_my_packing(uuid), public.fam_horizon_packing_tick(uuid, boolean) from public, anon;
grant execute on function public.fam_horizon_packing_set(uuid[], text, uuid[], text, text, int),
  public.fam_horizon_packing_delete(uuid[]), public.fam_horizon_my_packing_trips(),
  public.fam_horizon_my_packing(uuid), public.fam_horizon_packing_tick(uuid, boolean) to authenticated;

notify pgrst, 'reload schema';
