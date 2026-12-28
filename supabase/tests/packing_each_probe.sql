-- Probe for 20261227190000_horizon_packing_each_quantity.sql and 20261227191000_trip_docs_covers_family_read.sql.
-- Never commits: one transaction that always ends in `raise exception 'PROBE_RESULTS ...'`.
-- Run it by pasting the two migrations where the \ir lines are (the CLI has no \ir):
--   supabase db query --linked --project-ref <ref> -f <the composed file>
-- Needs a family with two admins (the owner first), one child with a login, and an admin of another family.
-- Writes only to a TEST trip made here; real rows are only counted.

begin;

create temp table before_counts as select
  (select count(*) from public.fam_trip_packing) packing, (select count(*) from public.fam_packing_template_items) tmpl;

\ir ../migrations/20261227190000_horizon_packing_each_quantity.sql
\ir ../migrations/20261227191000_trip_docs_covers_family_read.sql

create temp table res (ord serial, ac text, ok boolean, detail text);
create temp table ids (k text primary key, v uuid);
grant all on res, ids, before_counts to public;
grant usage, select on sequence res_ord_seq to public;
create function pg_temp.rec(a text, o boolean, d text default '') returns void language sql as
  $$ insert into res (ac, ok, detail) values (a, coalesce(o, false), d) $$;
create function pg_temp.i(p text) returns uuid language sql as $$ select v from ids where k = p $$;
create function pg_temp.become(p uuid) returns void language plpgsql as $$
begin
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', p, 'role', 'authenticated')::text, true);
  set local role authenticated;
end $$;
create function pg_temp.owner() returns void language plpgsql as $$ begin reset role; end $$;
-- The error message a statement raises, or 'no error'.
create function pg_temp.err(q text) returns text language plpgsql as $$
begin execute q; return 'no error'; exception when others then return sqlerrm; end $$;
create function pg_temp.tasks(p uuid) returns int language sql as
  $$ select count(*)::int from public.tm_task_trip_mirror where target = 'packing' and horizon_id = p $$;
create function pg_temp.trip_tasks() returns int language sql as
  $$ select count(*)::int from public.tm_task_trip_mirror where target = 'packing' and trip_id = pg_temp.i('trip') $$;

insert into ids select 'me', id from people where user_id = 'd41cf415-7b8a-4280-993f-23cb79637580';
insert into ids select 'me_uid', user_id from people where id = pg_temp.i('me');
insert into ids select 'fam', family_id from people where id = pg_temp.i('me');
insert into ids select 'ad', id from people where family_id = pg_temp.i('fam') and role = 'admin' and user_id is not null and id <> pg_temp.i('me') limit 1;
insert into ids select 'ad_uid', user_id from people where id = pg_temp.i('ad');
insert into ids select 'kid', id from people where family_id = pg_temp.i('fam') and role = 'child' and user_id is not null limit 1;
insert into ids select 'kid_uid', user_id from people where id = pg_temp.i('kid');
insert into ids select 'foreign_uid', user_id from people where family_id <> pg_temp.i('fam') and role = 'admin' and user_id is not null limit 1;
insert into ids values ('trip', gen_random_uuid()), ('ended', gen_random_uuid());
insert into fam_trips (id, family_id, name, travelers, depart_date, return_date)
  select pg_temp.i('trip'), pg_temp.i('fam'), 'TEST packing', array_agg(name), current_date + 30, current_date + 33
    from people where id in (pg_temp.i('me'), pg_temp.i('ad'), pg_temp.i('kid'));
insert into fam_trips (id, family_id, name, travelers, depart_date, return_date)
  select pg_temp.i('ended'), pg_temp.i('fam'), 'TEST ended', array_agg(name), current_date - 30, current_date - 27
    from people where id in (pg_temp.i('me'), pg_temp.i('kid'));

do $$
declare n int; m int; g uuid; a uuid; b uuid; c uuid; r record; t text; v jsonb;
begin
  -- AC1 ---------------------------------------------------------------------------------------------
  select count(*) into n from fam_trip_packing where quantity = 1 and pack_group is null and checked_by is null and checked_at is null;
  select packing into m from before_counts;
  perform pg_temp.rec('AC1 packing rows default', n = m, n || ' of ' || m);
  select count(*) into n from fam_packing_template_items where scope = 'each' and quantity = 1;
  select tmpl into m from before_counts;
  perform pg_temp.rec('AC1 template items default', n = m, n || ' of ' || m);
  select count(*) into n from pg_trigger where tgrelid = 'fam_trip_packing'::regclass and not tgisinternal;
  perform pg_temp.rec('AC1 triggers', n = 3, n::text);

  -- AC6 Shared -> Each -> Shared ---------------------------------------------------------------------
  perform pg_temp.become(pg_temp.i('me_uid'));
  insert into fam_trip_packing (trip_id, item, checked) values (pg_temp.i('trip'), 'TEST sunscreen', true) returning id into a;
  perform pg_temp.rec('AC2 Orbit insert', (select quantity = 1 and pack_group is null from fam_trip_packing where id = a));
  perform count(*) from fam_horizon_packing_set(array[a], 'each',
    array[pg_temp.i('me'), pg_temp.i('ad'), pg_temp.i('kid'), pg_temp.i('me')], 'TEST sunscreen ', 'TEST cat', 4);
  select count(*), count(distinct pack_group), count(*) filter (where checked or checked_by is not null), min(quantity)
    into r from fam_trip_packing where trip_id = pg_temp.i('trip');
  perform pg_temp.owner();
  select count(*) into m from tm_tasks k join tm_task_trip_mirror x on x.task_id = k.id
    join fam_trip_packing p on p.id = x.horizon_id join people pe on pe.id = p.member_id
   where p.trip_id = pg_temp.i('trip') and k.user_id = pe.user_id and k.status = 'todo' and k.title = 'TEST sunscreen';
  perform pg_temp.rec('AC6 shared to each: 3 linked unticked copies, own tasks',
    r.count = 3 and (r is not null) and m = 3 and exists (select 1 from fam_trip_packing where id = a and pack_group is not null),
    r::text || ' tasks ' || m);
  -- Same call again with the original id only.
  perform pg_temp.become(pg_temp.i('me_uid'));
  update fam_trip_packing set checked = true where trip_id = pg_temp.i('trip') and member_id = pg_temp.i('ad');
  perform count(*) from fam_horizon_packing_set(array[a, gen_random_uuid()], 'each',
    array[pg_temp.i('me'), pg_temp.i('ad'), pg_temp.i('kid')], 'TEST sunscreen', 'TEST cat', 4);
  select count(*), count(distinct pack_group), count(*) filter (where checked) into r from fam_trip_packing where trip_id = pg_temp.i('trip');
  perform pg_temp.rec('AC6 each repeated: same rows, ticks kept', r::text = '(3,1,1)', r::text);
  -- Drop one person, keep the others.
  perform count(*) from fam_horizon_packing_set(array[a], 'each', array[pg_temp.i('ad'), pg_temp.i('kid')], 'TEST lotion', null, 1);
  perform pg_temp.owner();
  select count(*) into n from fam_trip_packing where trip_id = pg_temp.i('trip') and item = 'TEST lotion' and category is null;
  select count(*) into m from tm_tasks k join tm_task_trip_mirror x on x.task_id = k.id where x.trip_id = pg_temp.i('trip') and k.title = 'TEST lotion';
  perform pg_temp.rec('AC6 each minus one person', n = 2 and m = 2 and pg_temp.trip_tasks() = 2, n || '/' || m);
  -- Merge to Shared, twice.
  select id into b from fam_trip_packing where trip_id = pg_temp.i('trip') and member_id = pg_temp.i('kid');
  select id into c from fam_trip_packing where trip_id = pg_temp.i('trip') and member_id = pg_temp.i('ad');
  perform pg_temp.become(pg_temp.i('me_uid'));
  select array_agg(s.id) as x into r from fam_horizon_packing_set(array[b, c], 'shared', null, 'TEST lotion', 'TEST cat', 1) s;
  a := r.x[1];
  select array_agg(s.id) as x into r from fam_horizon_packing_set(array[b, c], 'shared', null, 'TEST lotion', 'TEST cat', 1) s;
  perform pg_temp.owner();
  select count(*), count(*) filter (where checked and member_id is null and pack_group is null) into n, m from fam_trip_packing where trip_id = pg_temp.i('trip');
  perform pg_temp.rec('AC6 each to shared: 1 ticked row, repeat gives the same id',
    n = 1 and m = 1 and cardinality(r.x) = 1 and r.x[1] = a, n || '/' || m);
  select string_agg(k.status || ' ' || l.name || ' shared=' || exists (select 1 from tm_list_shares s where s.list_id = l.id), ', ') into t
    from tm_tasks k join tm_task_trip_mirror x on x.task_id = k.id left join tm_lists l on l.id = k.list_id where x.trip_id = pg_temp.i('trip');
  perform pg_temp.rec('AC6 shared row has one done task in the shared list', pg_temp.trip_tasks() = 1 and t like 'done % shared=true', t);
  -- One person.
  perform pg_temp.become(pg_temp.i('me_uid'));
  perform count(*) from fam_horizon_packing_set(array[a], 'one', array[pg_temp.i('kid')], 'TEST lotion', null, 1);
  perform pg_temp.owner();
  perform pg_temp.rec('shared to one person', (select member_id = pg_temp.i('kid') and pack_group is null from fam_trip_packing where id = a)
    and (select k.user_id = pg_temp.i('kid_uid') from tm_tasks k join tm_task_trip_mirror x on x.task_id = k.id where x.horizon_id = a));
  -- Ended trip: no new tasks.
  perform pg_temp.become(pg_temp.i('me_uid'));
  insert into fam_trip_packing (trip_id, item) values (pg_temp.i('ended'), 'TEST tent') returning id into b;
  perform count(*) from fam_horizon_packing_set(array[b], 'each', array[pg_temp.i('me'), pg_temp.i('kid')], 'TEST tent', null, 1);
  perform pg_temp.owner();
  select count(*) into n from tm_task_trip_mirror where trip_id = pg_temp.i('ended');
  perform pg_temp.rec('ended trip: 2 copies, no tasks', n = 0 and (select count(*) = 2 from fam_trip_packing where trip_id = pg_temp.i('ended')), n::text);

  -- AC2 old builds ----------------------------------------------------------------------------------
  perform pg_temp.become(pg_temp.i('me_uid'));
  insert into fam_trip_packing (trip_id, item) values (pg_temp.i('trip'), 'TEST outfits') returning id into a;
  perform count(*) from fam_horizon_packing_set(array[a], 'each', array[pg_temp.i('me'), pg_temp.i('ad'), pg_temp.i('kid')], 'TEST outfits', null, 4);
  select id, pack_group into b, g from fam_trip_packing where trip_id = pg_temp.i('trip') and item = 'TEST outfits' and member_id = pg_temp.i('kid');
  perform pg_temp.become(pg_temp.i('kid_uid'));
  perform fam_horizon_packing_tick(b, true);
  perform pg_temp.become(pg_temp.i('me_uid'));
  insert into fam_trip_packing (id, trip_id, member_id, item, checked, auto_suggested, category)
    values (b, pg_temp.i('trip'), pg_temp.i('kid'), 'TEST outfits', true, false, 'Clothes')
    on conflict (id) do update set trip_id = excluded.trip_id, member_id = excluded.member_id, item = excluded.item,
      checked = excluded.checked, auto_suggested = excluded.auto_suggested, category = excluded.category;
  select quantity, pack_group, checked_by, checked_at is not null as at, category into r from fam_trip_packing where id = b;
  perform pg_temp.rec('AC2/AC16 7-key upsert keeps quantity, group and his stamp',
    r.quantity = 4 and r.pack_group = g and r.checked_by = pg_temp.i('kid') and r.at and r.category = 'Clothes', r::text);
  -- New build's 9-key upsert that also reassigns to someone already on the line.
  insert into fam_trip_packing (id, trip_id, member_id, item, checked, auto_suggested, category, quantity, pack_group)
    values (b, pg_temp.i('trip'), pg_temp.i('ad'), 'TEST outfits', true, false, null, 4, g)
    on conflict (id) do update set member_id = excluded.member_id, item = excluded.item, checked = excluded.checked,
      category = excluded.category, quantity = excluded.quantity, pack_group = excluded.pack_group;
  select count(*) filter (where pack_group = g), count(*) filter (where pack_group is null) into n, m
    from fam_trip_packing where trip_id = pg_temp.i('trip') and item = 'TEST outfits';
  perform pg_temp.rec('AC2 reassigning one copy detaches only that copy', n = 2 and m = 1, n || '/' || m);
  update fam_trip_packing set item = 'TEST shoes' where trip_id = pg_temp.i('trip') and pack_group = g and member_id = pg_temp.i('me');
  select count(*) into n from fam_trip_packing where pack_group = g;
  perform pg_temp.rec('AC2 renaming one copy detaches only that copy', n = 1, n::text);
  update fam_trip_packing set member_id = null where pack_group = g;
  select count(*) into n from fam_trip_packing where pack_group = g;
  perform pg_temp.rec('AC2 old build makes a copy shared', n = 0, n::text);

  -- AC15 stamps ---------------------------------------------------------------------------------------
  insert into fam_trip_packing (trip_id, member_id, item) values (pg_temp.i('trip'), pg_temp.i('kid'), 'TEST hat') returning id into a;
  perform pg_temp.owner();
  perform fam_carousel__create_packing_task(a, null);
  perform pg_temp.become(pg_temp.i('ad_uid'));
  update fam_trip_packing set checked = true where id = a;
  select checked_by, checked_at is not null as at into r from fam_trip_packing where id = a;
  perform pg_temp.rec('AC15 direct patch stamps', r.checked_by = pg_temp.i('ad') and r.at);
  update fam_trip_packing set checked = false where id = a;
  select checked_by, checked_at into r from fam_trip_packing where id = a;
  perform pg_temp.rec('AC15 direct untick clears', r.checked_by is null and r.checked_at is null);
  perform pg_temp.become(pg_temp.i('me_uid'));
  perform fam_carousel_set_packing_checked(a, true);
  perform pg_temp.rec('AC15 Carousel function stamps', (select checked_by = pg_temp.i('me') from fam_trip_packing where id = a));
  perform fam_carousel_set_packing_checked(a, false);
  perform pg_temp.rec('AC15 Carousel untick clears', (select checked_by is null and checked_at is null from fam_trip_packing where id = a));
  perform pg_temp.become(pg_temp.i('kid_uid'));
  update tm_tasks set status = 'done', completed_at = now() where id = (select task_id from tm_task_trip_mirror where horizon_id = a);
  perform pg_temp.owner();
  perform pg_temp.rec('AC15 child finishing the Orbit task stamps him', (select checked and checked_by = pg_temp.i('kid') from fam_trip_packing where id = a));
  perform pg_temp.become(pg_temp.i('me_uid'));
  perform fam_carousel_set_packing_checked(a, false);
  perform pg_temp.owner();
  perform pg_temp.rec('AC23 adult untick reopens his task', (select status = 'todo' from tm_tasks where id = (select task_id from tm_task_trip_mirror where horizon_id = a)));

  -- AC17 the child's tick -------------------------------------------------------------------------------
  perform pg_temp.become(pg_temp.i('kid_uid'));
  v := fam_horizon_packing_tick(a, true);
  perform pg_temp.owner();
  perform pg_temp.rec('AC17 own row and task done', (select checked and checked_by = pg_temp.i('kid') from fam_trip_packing where id = a)
    and (select status = 'done' from tm_tasks where id = (select task_id from tm_task_trip_mirror where horizon_id = a)), v::text);
  insert into fam_trip_packing (trip_id, item) values (pg_temp.i('trip'), 'TEST shared') returning id into b;
  insert into fam_trip_packing (trip_id, member_id, item) values (pg_temp.i('trip'), pg_temp.i('ad'), 'TEST theirs') returning id into c;
  perform pg_temp.become(pg_temp.i('kid_uid'));
  t := pg_temp.err(format('select fam_horizon_packing_tick(%L, true)', b));
  perform pg_temp.rec('AC17 shared row refused', t = 'not_your_item', t);
  t := pg_temp.err(format('select fam_horizon_packing_tick(%L, true)', c));
  perform pg_temp.rec('AC17 another person''s row refused', t = 'not_your_item', t);

  -- AC18 the child's access -----------------------------------------------------------------------------
  select count(*) into n from fam_trip_packing;
  perform pg_temp.rec('AC18 table read returns 0', n = 0, n::text);
  t := pg_temp.err(format('insert into fam_trip_packing (trip_id, item) values (%L, %L)', pg_temp.i('trip'), 'TEST no'));
  perform pg_temp.rec('AC18 insert refused', t like '%row-level security%', t);
  update fam_trip_packing set checked = true; get diagnostics n = row_count;
  delete from fam_trip_packing; get diagnostics m = row_count;
  perform pg_temp.rec('AC18 update and delete touch 0', n = 0 and m = 0, n || '/' || m);
  select string_agg(y.name || ' ' || y.mine_packed || '/' || y.mine_total || ' of ' || y.packed || '/' || y.total, '; ') into t from fam_horizon_my_packing_trips() y;
  perform pg_temp.rec('AC18 my trips: TEST and Disneyland, not the ended one', t like '%TEST packing%' and t not like '%TEST ended%', t);
  select count(*) into n from fam_horizon_my_packing(pg_temp.i('trip'));
  select count(*) into m from fam_horizon_my_packing(pg_temp.i('trip')) where is_mine and ticked_by_me;
  perform pg_temp.rec('AC18 my packing shows all rows', n > 5 and m = 1, n || ' rows, ticked by me ' || m);
  select count(*) into n from fam_horizon_my_packing('a0e12ff2-4ca9-4b17-8e2d-b909169c5431');
  select count(*) into m from fam_horizon_my_packing('390f3c04-6130-4ef8-a97e-7cf62f48c477');
  perform pg_temp.owner();
  perform pg_temp.rec('AC18 real trips: Disneyland all, Aftershock 0',
    n = (select count(*) from fam_trip_packing where trip_id = 'a0e12ff2-4ca9-4b17-8e2d-b909169c5431') and m = 0, n || '/' || m);

  -- AC7 ----------------------------------------------------------------------------------------------------
  perform pg_temp.become(pg_temp.i('kid_uid'));
  t := pg_temp.err(format('select fam_horizon_packing_set(array[%L]::uuid[], %L, null, %L, null, 1)', a, 'shared', 'x'));
  perform pg_temp.rec('AC7 child refused set', t like 'only admins%', t);
  t := pg_temp.err(format('select fam_horizon_packing_delete(array[%L]::uuid[])', a));
  perform pg_temp.rec('AC7 child refused delete', t like 'only admins%', t);
  perform pg_temp.become(pg_temp.i('foreign_uid'));
  t := pg_temp.err(format('select fam_horizon_packing_set(array[%L]::uuid[], %L, null, %L, null, 1)', a, 'shared', 'x'));
  perform pg_temp.rec('AC7 other family refused set', t = 'packing_item_not_found', t);
  v := fam_horizon_packing_delete(array[a]);
  perform pg_temp.rec('AC7 other family deletes 0', v->>'deleted' = '0', v::text);
  select count(*) into n from fam_horizon_my_packing(pg_temp.i('trip'));
  perform pg_temp.rec('AC7 other family reads 0', n = 0, n::text);
  perform pg_temp.owner();
  select count(*) into n from pg_proc where pronamespace = 'public'::regnamespace
     and proname in ('fam_horizon_packing_set', 'fam_horizon_packing_delete', 'fam_horizon_my_packing_trips', 'fam_horizon_my_packing', 'fam_horizon_packing_tick')
     and has_function_privilege('authenticated', oid, 'execute') and not has_function_privilege('anon', oid, 'execute');
  select count(*) into m from pg_proc where pronamespace = 'public'::regnamespace
     and proname in ('fam_horizon__packing_drop', 'fam_horizon__packing_place_task', 'fam_trip_packing_stamp_check', 'fam_trip_packing_detach_copy')
     and (has_function_privilege('authenticated', oid, 'execute') or has_function_privilege('anon', oid, 'execute'));
  perform pg_temp.rec('AC7 grants', n = 5 and m = 0, n || '/' || m);

  -- Bad input and the whole-line delete ------------------------------------------------------------------------
  perform pg_temp.become(pg_temp.i('me_uid'));
  t := pg_temp.err(format('select fam_horizon_packing_set(array[%L]::uuid[], %L, array[%L]::uuid[], %L, null, 100)', a, 'one', pg_temp.i('me'), 'x'));
  perform pg_temp.rec('quantity 100 refused', t = 'invalid_quantity', t);
  t := pg_temp.err(format('select fam_horizon_packing_set(array[%L]::uuid[], %L, array[%L]::uuid[], %L, null, 1)', a, 'each', gen_random_uuid(), 'x'));
  perform pg_temp.rec('non-traveller refused', t = 'not_a_traveler', t);
  t := pg_temp.err(format('select fam_horizon_packing_set(array[%L, %L]::uuid[], %L, null, %L, null, 1)', a, (select id from fam_trip_packing where trip_id = pg_temp.i('ended') limit 1), 'shared', 'x'));
  perform pg_temp.rec('two trips refused', t = 'more_than_one_trip', t);
  perform count(*) from fam_horizon_packing_set(array[b], 'each', array[pg_temp.i('me'), pg_temp.i('ad'), pg_temp.i('kid')], 'TEST towel', null, 1);
  v := fam_horizon_packing_delete(array(select id from fam_trip_packing where trip_id = pg_temp.i('trip') and item = 'TEST towel'));
  perform pg_temp.owner();
  select count(*) into n from tm_tasks where title = 'TEST towel';
  perform pg_temp.rec('line delete takes rows and tasks', v->>'deleted' = '3' and v->>'tasks_deleted' = '3' and n = 0, v::text || ' left ' || n);

  -- AC16 deleting the person who ticked --------------------------------------------------------------------------
  insert into people (family_id, name, role) values (pg_temp.i('fam'), 'TEST person', 'none') returning id into c;
  update fam_trip_packing set checked_by = c where id = a;
  delete from people where id = c;
  select checked, checked_by into r from fam_trip_packing where id = a;
  perform pg_temp.rec('AC16 deleting a person nulls checked_by', r.checked and r.checked_by is null, r::text);

  -- Covers ---------------------------------------------------------------------------------------------------------
  select count(*) filter (where (storage.foldername(name))[2] = 'covers'), count(*) into n, m from storage.objects
   where bucket_id = 'trip-docs' and lower((storage.foldername(name))[1]) = pg_temp.i('fam')::text;
  perform pg_temp.become(pg_temp.i('kid_uid'));
  select count(*) filter (where (storage.foldername(name))[2] = 'covers') as cov, count(*) as al into r from storage.objects where bucket_id = 'trip-docs';
  perform pg_temp.rec('covers: child reads covers only', r.cov = n and r.al = n and n > 0, r::text || ' of ' || n || '/' || m);
  t := pg_temp.err(format('insert into storage.objects (bucket_id, name) values (%L, %L)', 'trip-docs', pg_temp.i('fam') || '/covers/TEST.jpg'));
  perform pg_temp.rec('covers: child insert refused', t like '%row-level security%', t);
  update storage.objects set metadata = metadata where bucket_id = 'trip-docs'; get diagnostics n = row_count;
  perform pg_temp.rec('covers: child update 0', n = 0, n::text);
  perform pg_temp.become(pg_temp.i('me_uid'));
  select count(*) into n from storage.objects where bucket_id = 'trip-docs';
  perform pg_temp.rec('covers: admin unchanged', n = m, n || ' of ' || m);
  perform pg_temp.become(pg_temp.i('foreign_uid'));
  select count(*) into n from storage.objects where bucket_id = 'trip-docs' and lower((storage.foldername(name))[1]) = pg_temp.i('fam')::text;
  perform pg_temp.rec('covers: other family reads 0', n = 0, n::text);
  perform pg_temp.owner();
end $$;

do $$ begin
  raise exception 'PROBE_RESULTS % failed: % / all: %',
    (select count(*) from res where not ok),
    (select coalesce(jsonb_agg(jsonb_build_object('ac', ac, 'd', detail) order by ord), '[]') from res where not ok),
    (select jsonb_agg(ac || ' | ' || coalesce(detail, '') order by ord) from res);
end $$;

rollback;
