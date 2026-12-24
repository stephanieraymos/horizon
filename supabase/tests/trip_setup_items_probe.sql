-- Probe for 20261224100000_horizon_trip_setup_items.sql (horizon#22, phase 3a). Never commits.
-- Everything, the migration included, runs inside ONE transaction that ends in ROLLBACK, so nothing
-- is created in the database. Needs a family project where reviewer@theglade.family exists, plus a user
-- in another family and one child user (AC4/AC7 skip their step if none exist and say so).
--   psql:  the \ir lines below pull the migrations in.
--   MCP execute_sql (no \ir): paste both migrations' text where the \ir lines are, and replace the final
--   select with the `raise exception 'PROBE_RESULTS ...'` block, so the result survives the abort.
-- AC9 (child, today only) also needs a child with a fam_family_members row; its trips sit around current_date
-- because the child RLS window is CURRENT_DATE-7..+1 (all rolled back).
-- Test data uses a TEST trip and far-future dates (2031) that hold no real rows.

begin;

\ir ../migrations/20261224100000_horizon_trip_setup_items.sql
\ir ../migrations/20261224110000_horizon_trip_setup_traveller_rule.sql
\ir ../migrations/20261224120000_horizon_trip_setup_child_today.sql

-- ---- harness (temp objects, gone with the rollback) -------------------------------------------
create temp table ctx (k text primary key, v text);
create temp table probe_res (ord serial, ac text, ok boolean, detail text);
grant all on ctx, probe_res to public;
grant usage, select on sequence probe_res_ord_seq to public;

create function pg_temp.rec(p_ac text, p_ok boolean, p_detail text) returns void
language sql as $$ insert into probe_res (ac, ok, detail) values (p_ac, p_ok, p_detail) $$;

create function pg_temp.cx(p_k text) returns text language sql as $$ select v from ctx where k = p_k $$;

create function pg_temp.become(p_uid uuid) returns void language plpgsql as $$
begin
  reset role;
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  set local role authenticated;
end $$;

create function pg_temp.admin() returns void language plpgsql as $$ begin reset role; end $$;

-- ---- setup as the table owner: TEST trips, habits and one pre-existing work day ----------------
-- od_routine_steps_stamp insists the habit owner is a child; the test habit's owner is the tester, so the
-- user triggers on that table are switched off (inside this rolled-back transaction only).
alter table public.od_routine_steps disable trigger user;
do $$
declare
  u uuid; u2 uuid; uc uuid; fam uuid; fam2 uuid; nm text; base date;
  t uuid; t2 uuid; t3 uuid; ha uuid; hb uuid; hc uuid;
begin
  select id into u from auth.users where email = 'reviewer@theglade.family';
  select family_id, name into fam, nm from public.people where user_id = u;
  select user_id, family_id into u2, fam2 from public.people
   where user_id is not null and family_id <> fam and coalesce(role, '') <> 'child' limit 1;
  select user_id into uc from public.people where user_id is not null and role = 'child' limit 1;
  -- the Monday that starts the test week (far future)
  base := date '2031-03-01' + ((8 - extract(isodow from date '2031-03-01')::int) % 7);
  if exists (select 1 from public.work_days where user_id = u and date between base - 10 and base + 40)
     or exists (select 1 from public.tm_habit_completions where user_id = u and date between base - 10 and base + 40) then
    raise exception 'test dates are not empty for the test user';
  end if;
  -- trip: depart base+7 (Mon), return base+11 (Fri); window for offers = base .. base+11
  insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
    values (fam, 'TEST trip p3', base + 7, base + 11, array[nm], u) returning id into t;
  insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
    values (fam, 'TEST trip p3 decline', base + 7, base + 11, array[nm], u) returning id into t3;
  if fam2 is not null then
    insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
      values (fam2, 'TEST other family p3', base + 7, base + 11, array[nm], u2) returning id into t2;
  end if;
  insert into public.tm_habits (user_id, name) values (u, 'TEST habit A') returning id into ha;
  insert into public.tm_habits (user_id, name) values (u, 'TEST habit B routine') returning id into hb;
  insert into public.tm_habits (user_id, name, is_archived) values (u, 'TEST habit C archived', true) returning id into hc;
  insert into public.od_routine_steps (habit_id, child_user_id, family_id, title, active)
    values (hb, u, fam, 'TEST step', true);
  -- Wednesday of the week already has a work day she set herself; habit A already has a completion
  insert into public.work_days (user_id, date, day_type, leave_type, hours, notes)
    values (u, base + 2, 'home', null, 4, 'keep me');
  insert into public.tm_habit_completions (habit_id, user_id, date, value, skipped)
    values (ha, u, base + 1, 1, false);
  insert into ctx values ('u', u::text), ('u2', coalesce(u2::text, '')), ('uc', coalesce(uc::text, '')),
    ('base', base::text), ('t', t::text), ('t2', coalesce(t2::text, '')), ('t3', t3::text),
    ('ha', ha::text), ('hb', hb::text), ('hc', hc::text);
end $$;

-- ---- AC1: table + 4 functions exist; anon (and PUBLIC) hold nothing ---------------------------
do $$
declare n_fn int; n_anon_tbl int; n_anon_fn int; n_auth_fn int; n_tbl int;
begin
  select count(*) into n_tbl from pg_class where oid = 'public.fam_trip_setup_items'::regclass;
  select count(*) into n_fn from pg_proc where pronamespace = 'public'::regnamespace
    and proname in ('fam_trip_setup_add_vacation', 'fam_trip_setup_skip_habits', 'fam_trip_setup_undo', 'fam_trip_setup_trim');
  select count(*) into n_anon_tbl from information_schema.role_table_grants
    where table_schema = 'public' and table_name = 'fam_trip_setup_items' and grantee in ('anon', 'PUBLIC');
  select count(*) into n_anon_fn from information_schema.routine_privileges
    where routine_schema = 'public' and routine_name like 'fam_trip_setup_%' and grantee in ('anon', 'PUBLIC');
  select count(*) into n_auth_fn from information_schema.routine_privileges
    where routine_schema = 'public' and routine_name like 'fam_trip_setup_%' and grantee = 'authenticated' and privilege_type = 'EXECUTE';
  perform pg_temp.rec('AC1', n_tbl = 1 and n_fn = 4 and n_anon_tbl = 0 and n_anon_fn = 0 and n_auth_fn = 4,
    format('table=%s functions=%s anon/public table grants=%s anon/public execute=%s authenticated execute=%s',
           n_tbl, n_fn, n_anon_tbl, n_anon_fn, n_auth_fn));
end $$;

-- ---- AC2: add_vacation over the week with an existing Wednesday -------------------------------
select pg_temp.become(pg_temp.cx('u')::uuid);
do $$
declare
  u uuid := pg_temp.cx('u')::uuid; t uuid := pg_temp.cx('t')::uuid; base date := pg_temp.cx('base')::date;
  wed_before text; wed_after text; r1 jsonb; r2 jsonb; cnt int; ledger int; dec record; stray int;
begin
  select row_to_json(w)::text into wed_before from public.work_days w where user_id = u and date = base + 2;
  -- Mon..Sun of the week, plus a weekday far outside the window (must be ignored)
  r1 := public.fam_trip_setup_add_vacation(t,
          (select array_agg(base + i) from generate_series(0, 6) i) || array[base - 30], base, base + 11);
  select row_to_json(w)::text into wed_after from public.work_days w where user_id = u and date = base + 2;
  select count(*) into cnt from public.work_days where user_id = u and date between base and base + 6
     and day_type = 'day_off' and leave_type = 'vacation' and hours = 8 and notes is null;
  select count(*) into stray from public.work_days where user_id = u and date in (base - 30, base + 5, base + 6);
  select count(*) into ledger from public.fam_trip_setup_items
    where user_id = u and trip_id = t and target = 'spect_vacation' and outcome = 'created' and target_row_id is not null;
  select * into dec from public.fam_trip_setup_items
    where user_id = u and trip_id = t and target = 'spect_vacation' and day is null;
  r2 := public.fam_trip_setup_add_vacation(t, (select array_agg(base + i) from generate_series(0, 4) i), base, base + 11);
  perform pg_temp.rec('AC2',
    r1 = '{"created":4,"existing":1}'::jsonb and wed_before = wed_after and cnt = 4 and stray = 0 and ledger = 4
    and dec.outcome = 'accepted' and dec.from_day = base and dec.to_day = base + 11
    and (r2->>'created')::int = 0,
    format('first=%s wed_identical=%s new_vacation_rows=%s weekend/outside_rows=%s ledger_created=%s decision=%s %s..%s repeat=%s',
           r1, wed_before = wed_after, cnt, stray, ledger, dec.outcome, dec.from_day, dec.to_day, r2));
end $$;

-- ---- AC3: undo deletes unchanged, keeps an edited one ('changed'), tolerates one already gone ---
do $$
declare
  u uuid := pg_temp.cx('u')::uuid; t uuid := pg_temp.cx('t')::uuid; base date := pg_temp.cx('base')::date;
  r jsonb; r_again jsonb; left_rows int; thu_ok boolean; wed_ok boolean; oc text[];
begin
  update public.work_days set leave_type = 'sick' where user_id = u and date = base + 3;   -- Thursday edited
  delete from public.work_days where user_id = u and date = base + 4;                        -- Friday gone
  r := public.fam_trip_setup_undo(t, 'spect_vacation');
  select count(*) into left_rows from public.work_days where user_id = u and date in (base, base + 1, base + 4);
  select exists (select 1 from public.work_days where user_id = u and date = base + 3 and leave_type = 'sick') into thu_ok;
  select exists (select 1 from public.work_days where user_id = u and date = base + 2 and notes = 'keep me' and hours = 4) into wed_ok;
  select array_agg(outcome order by day) into oc from public.fam_trip_setup_items
    where user_id = u and trip_id = t and target = 'spect_vacation' and day is not null;
  r_again := public.fam_trip_setup_undo(t, 'spect_vacation');
  perform pg_temp.rec('AC3',
    r = '{"undone":3,"changed":1}'::jsonb and left_rows = 0 and thu_ok and wed_ok
    and oc = array['undone', 'undone', 'changed', 'undone'] and r_again = '{"undone":0,"changed":0}'::jsonb,
    format('result=%s unchanged_rows_left=%s edited_kept=%s wed_untouched=%s ledger(Mon,Tue,Thu,Fri)=%s second_undo=%s',
           r, left_rows, thu_ok, wed_ok, oc, r_again));
end $$;

-- ---- AC5: trim removes only days outside the kept range ---------------------------------------
do $$
declare
  u uuid := pg_temp.cx('u')::uuid; t uuid := pg_temp.cx('t')::uuid; base date := pg_temp.cx('base')::date;
  r0 jsonb; r jsonb; kept int; gone int; thu_ok boolean;
begin
  -- re-offer: Mon, Tue and Fri come back (Wed and the edited Thu already exist)
  r0 := public.fam_trip_setup_add_vacation(t, (select array_agg(base + i) from generate_series(0, 4) i), base, base + 11);
  -- she comes home early: keep only Mon..Tue
  r := public.fam_trip_setup_trim(t, 'spect_vacation', base, base + 1);
  select count(*) into kept from public.work_days where user_id = u and date in (base, base + 1)
     and day_type = 'day_off' and leave_type = 'vacation';
  select count(*) into gone from public.work_days where user_id = u and date = base + 4;
  select exists (select 1 from public.work_days where user_id = u and date = base + 3 and leave_type = 'sick') into thu_ok;
  perform pg_temp.rec('AC5',
    (r0->>'created')::int = 3 and r = '{"undone":1,"changed":0}'::jsonb and kept = 2 and gone = 0 and thu_ok,
    format('re-offer=%s trim(keep Mon..Tue)=%s kept_rows=%s friday_rows=%s edited_thursday_untouched=%s', r0, r, kept, gone, thu_ok));
end $$;

-- ---- AC4: skip_habits (routine step / archived / existing completion / child caller) ----------
do $$
declare
  u uuid := pg_temp.cx('u')::uuid; t uuid := pg_temp.cx('t')::uuid; base date := pg_temp.cx('base')::date;
  ha uuid := pg_temp.cx('ha')::uuid; hb uuid := pg_temp.cx('hb')::uuid; hc uuid := pg_temp.cx('hc')::uuid;
  items jsonb; r jsonb; existing_ok boolean; routine_rows int; archived_rows int; new_ok boolean; outside int;
  rc jsonb; child_rows int; uc text := pg_temp.cx('uc'); child_err text := 'none'; rundo jsonb; existing_after boolean;
begin
  items := jsonb_build_array(
    jsonb_build_object('habit_id', ha, 'day', base + 1),     -- already has a completion
    jsonb_build_object('habit_id', ha, 'day', base + 3),     -- new
    jsonb_build_object('habit_id', hb, 'day', base + 3),     -- active routine step: ignored
    jsonb_build_object('habit_id', hc, 'day', base + 3),     -- archived: ignored
    jsonb_build_object('habit_id', ha, 'day', base + 30));   -- outside the window: ignored
  r := public.fam_trip_setup_skip_habits(t, items, base, base + 11);
  select exists (select 1 from public.tm_habit_completions where habit_id = ha and date = base + 1 and value = 1 and not skipped) into existing_ok;
  select count(*) into routine_rows from public.tm_habit_completions where habit_id = hb;
  select count(*) into archived_rows from public.tm_habit_completions where habit_id = hc;
  select exists (select 1 from public.tm_habit_completions where habit_id = ha and date = base + 3 and value = 0 and skipped) into new_ok;
  select count(*) into outside from public.tm_habit_completions where habit_id = ha and date = base + 30;
  perform pg_temp.rec('AC4a', r = '{"created":1,"existing":1}'::jsonb and existing_ok and routine_rows = 0
    and archived_rows = 0 and new_ok and outside = 0,
    format('result=%s existing_completion_untouched=%s routine_rows=%s archived_rows=%s new_skip=%s outside_window_rows=%s',
           r, existing_ok, routine_rows, archived_rows, new_ok, outside));

  -- undo of the habit skips leaves her own completion alone
  rundo := public.fam_trip_setup_undo(t, 'orbit_habit_skip');
  select exists (select 1 from public.tm_habit_completions where habit_id = ha and date = base + 1 and value = 1 and not skipped) into existing_after;
  perform pg_temp.rec('AC4b', rundo = '{"undone":1,"changed":0}'::jsonb and existing_after
    and not exists (select 1 from public.tm_habit_completions where habit_id = ha and date = base + 3),
    format('undo=%s existing_completion_still_there=%s', rundo, existing_after));

  -- child caller: created 0, no exception, no rows
  if uc = '' then
    perform pg_temp.rec('AC4c', null, 'SKIPPED: no child user with a login exists to impersonate');
  else
    perform pg_temp.become(uc::uuid);
    begin
      rc := public.fam_trip_setup_skip_habits(t, jsonb_build_array(jsonb_build_object('habit_id', ha, 'day', base + 4)), base, base + 11);
    exception when others then child_err := sqlerrm;
    end;
    perform pg_temp.become(u);
    select count(*) into child_rows from public.tm_habit_completions where habit_id = ha and date = base + 4;
    perform pg_temp.rec('AC4c', child_err = 'none' and (rc->>'created')::int = 0 and child_rows = 0,
      format('child caller result=%s error=%s rows_written=%s (impersonated by JWT sub; tm_points_caller_is_child() true)', rc, child_err, child_rows));
  end if;
end $$;

-- ---- AC6: decline row: once ok, repeat blocked, malformed (with a day) blocked ----------------
do $$
declare
  t3 uuid := pg_temp.cx('t3')::uuid; first_ok boolean := false; dup_blocked boolean := false;
  shape_blocked boolean := false; dup_state text; shape_state text; base date := pg_temp.cx('base')::date;
begin
  insert into public.fam_trip_setup_items (trip_id, target, outcome) values (t3, 'spect_vacation', 'declined');
  first_ok := true;
  begin
    insert into public.fam_trip_setup_items (trip_id, target, outcome) values (t3, 'spect_vacation', 'declined');
  exception when unique_violation then dup_blocked := true; dup_state := sqlstate;
  end;
  begin
    insert into public.fam_trip_setup_items (trip_id, target, day, outcome) values (t3, 'orbit_habit_skip', base, 'declined');
  exception when check_violation then shape_blocked := true; shape_state := sqlstate;
  end;
  perform pg_temp.rec('AC6', first_ok and dup_blocked and shape_blocked,
    format('first insert ok=%s repeat blocked=%s (%s) decline-with-a-day blocked=%s (%s)', first_ok, dup_blocked, dup_state, shape_blocked, shape_state));
end $$;

-- ---- AC7: a second user (other family) and another family's trip ------------------------------
do $$
declare
  u uuid := pg_temp.cx('u')::uuid; u2 text := pg_temp.cx('u2'); t uuid := pg_temp.cx('t')::uuid;
  t2 text := pg_temp.cx('t2'); base date := pg_temp.cx('base')::date;
  seen int; upd int; del int; r jsonb; ins_blocked boolean := false; ins_state text;
  r_other jsonb; ins_other_blocked boolean := false; own_rows int;
begin
  -- as the owner: a trip from another family is refused, and a direct ledger insert for it is blocked
  if t2 <> '' then
    r_other := public.fam_trip_setup_add_vacation(t2::uuid, array[base + 7], base, base + 11);
    begin
      insert into public.fam_trip_setup_items (trip_id, target, outcome) values (t2::uuid, 'spect_vacation', 'declined');
    exception when insufficient_privilege then ins_other_blocked := true;
    end;
  end if;
  select count(*) into own_rows from public.fam_trip_setup_items where trip_id = t;   -- owner sees her rows

  if u2 = '' then
    perform pg_temp.rec('AC7', null, 'SKIPPED: no user in another family exists');
    return;
  end if;
  perform pg_temp.become(u2::uuid);
  select count(*) into seen from public.fam_trip_setup_items where trip_id = t;
  update public.fam_trip_setup_items set outcome = 'undone' where trip_id = t;
  get diagnostics upd = row_count;
  delete from public.fam_trip_setup_items where trip_id = t;
  get diagnostics del = row_count;
  r := public.fam_trip_setup_add_vacation(t, array[base + 8], base, base + 11);
  begin
    insert into public.fam_trip_setup_items (trip_id, target, outcome) values (t, 'spect_vacation', 'declined');
  exception when insufficient_privilege then ins_blocked := true; ins_state := sqlstate;
  end;
  perform pg_temp.become(u);
  perform pg_temp.rec('AC7',
    own_rows > 0 and seen = 0 and upd = 0 and del = 0 and (r->>'created')::int = 0 and ins_blocked
    and (t2 = '' or (r_other->>'refused' = 'true' and ins_other_blocked)),
    format('owner sees %s rows; second user sees=%s updated=%s deleted=%s add_vacation=%s insert into her trip blocked=%s; owner->other-family trip: %s insert blocked=%s',
           own_rows, seen, upd, del, r, ins_blocked, r_other, ins_other_blocked));
end $$;

-- ---- AC8: traveller rule (mirrors TripModeTraveller): attendee-only passes, declined refused, stranger refused
select pg_temp.admin();
do $$
declare
  u uuid := pg_temp.cx('u')::uuid; base date := pg_temp.cx('base')::date; fam uuid; mid uuid; nm text;
  ta uuid; td uuid; ts uuid; tn uuid; tm uuid; ho uuid;
  ra jsonb; rd jsonb; rs jsonb; rn jsonb; rm jsonb; rh jsonb; created_a int; created_d int; created_s int;
begin
  select id, family_id, name into mid, fam, nm from public.fam_family_members where user_id = u;
  if mid is null then
    perform pg_temp.rec('AC8', null, 'SKIPPED: no fam_family_members row for the test user');
    return;
  end if;
  insert into public.tm_habits (user_id, name) values (u, 'TEST habit D') returning id into ho;
  -- attendee-only traveller: travelers empty, a non-declined attendee row by member_id
  insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
    values (fam, 'TEST trip p3 attendee', base + 7, base + 11, '{}', u) returning id into ta;
  insert into public.fam_trip_attendees (trip_id, family_id, member_id, name, status) values (ta, fam, mid, nm, 'going');
  -- declined attendee whose name is also in travelers
  insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
    values (fam, 'TEST trip p3 declined', base + 7, base + 11, array[nm], u) returning id into td;
  insert into public.fam_trip_attendees (trip_id, family_id, member_id, name, status) values (td, fam, mid, nm, 'declined');
  -- stranger: not in travelers, no attendee row
  insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
    values (fam, 'TEST trip p3 stranger', base + 7, base + 11, array['Somebody Else'], u) returning id into ts;
  -- name-only attendee row (member_id null), padded and upper-cased: passes
  insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
    values (fam, 'TEST trip p3 name-only', base + 7, base + 11, '{}', u) returning id into tn;
  insert into public.fam_trip_attendees (trip_id, family_id, member_id, name, status) values (tn, fam, null, '  ' || upper(nm) || ' ', 'going');
  -- name-only DECLINED row (member_id null) with her name in travelers: refused
  insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
    values (fam, 'TEST trip p3 name-declined', base + 7, base + 11, array[nm], u) returning id into tm;
  insert into public.fam_trip_attendees (trip_id, family_id, member_id, name, status) values (tm, fam, null, nm, 'declined');

  perform pg_temp.become(u);
  ra := public.fam_trip_setup_add_vacation(ta, array[base + 8], base, base + 11);
  rd := public.fam_trip_setup_add_vacation(td, array[base + 8], base, base + 11);
  rs := public.fam_trip_setup_add_vacation(ts, array[base + 8], base, base + 11);
  rn := public.fam_trip_setup_add_vacation(tn, array[base + 9], base, base + 11);
  rm := public.fam_trip_setup_add_vacation(tm, array[base + 8], base, base + 11);
  rh := public.fam_trip_setup_skip_habits(td, jsonb_build_array(jsonb_build_object('habit_id', ho, 'day', base + 8)), base, base + 11);
  created_a := (ra->>'created')::int; created_d := (rd->>'created')::int; created_s := (rs->>'created')::int;
  perform pg_temp.rec('AC8',
    created_a = 1 and coalesce(ra->>'refused', 'false') <> 'true'
    and created_d = 0 and rd->>'refused' = 'true'
    and created_s = 0 and rs->>'refused' = 'true'
    and (rn->>'created')::int = 1
    and rm->>'refused' = 'true' and rh->>'refused' = 'true'
    and not exists (select 1 from public.fam_trip_setup_items i where i.trip_id in (td, ts, tm))
    and not exists (select 1 from public.tm_habit_completions where habit_id = ho),
    format('attendee-only=%s declined(name in travelers)=%s stranger=%s name-only padded=%s name-only declined=%s declined skip_habits=%s',
           ra, rd, rs, rn, rm, rh));
end $$;

-- ---- AC9: child caller, today only (20261224120000) + adult multi-day unchanged ---------------------
select pg_temp.admin();
do $$
declare
  u uuid := pg_temp.cx('u')::uuid; uc text := pg_temp.cx('uc'); t uuid := pg_temp.cx('t')::uuid;
  base date := pg_temp.cx('base')::date; ha uuid := pg_temp.cx('ha')::uuid;
  today date := current_date; cfam uuid; cmid uuid; cnm text;
  tc uuid; tfar uuid; tout uuid; hc1 uuid;
  r_one jsonb; r_two jsonb; r_out jsonb; r_rls jsonb; r_undo jsonb; r_adult jsonb;
  rows_one int; rows_two int; rows_rls int; rows_after_undo int; adult_rows int; err text := 'none';
begin
  if uc = '' then
    perform pg_temp.rec('AC9', null, 'SKIPPED: no child user with a login exists to impersonate');
    return;
  end if;
  select id, family_id, name into cmid, cfam, cnm from public.fam_family_members where user_id = uc::uuid;
  if cmid is null then
    perform pg_temp.rec('AC9', null, 'SKIPPED: the child has no fam_family_members row');
    return;
  end if;
  insert into public.tm_habits (user_id, name) values (uc::uuid, 'TEST child habit') returning id into hc1;
  -- trip covering today (depart today, return today+3), the child is a traveller
  insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
    values (cfam, 'TEST trip p3 child', today, today + 3, array[cnm], uc::uuid) returning id into tc;
  -- trip that starts far after today: today is outside [depart-7 .. return]
  insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
    values (cfam, 'TEST trip p3 child far', today + 30, today + 33, array[cnm], uc::uuid) returning id into tfar;
  -- trip whose window (depart-7) opens at today+13: a day of today+15 is in the trip but outside the child RLS window
  insert into public.fam_trips (family_id, name, depart_date, return_date, travelers, created_by)
    values (cfam, 'TEST trip p3 child rls', today + 20, today + 23, array[cnm], uc::uuid) returning id into tout;

  perform pg_temp.become(uc::uuid);
  begin
    r_one := public.fam_trip_setup_skip_habits(tc, jsonb_build_array(
      jsonb_build_object('habit_id', hc1, 'day', today), jsonb_build_object('habit_id', hc1, 'day', today)), today, today + 3);
    r_two := public.fam_trip_setup_skip_habits(tc, jsonb_build_array(
      jsonb_build_object('habit_id', hc1, 'day', today - 1), jsonb_build_object('habit_id', hc1, 'day', today)), today, today + 3);
    r_out := public.fam_trip_setup_skip_habits(tfar, jsonb_build_array(jsonb_build_object('habit_id', hc1, 'day', today)), today + 30, today + 33);
    r_rls := public.fam_trip_setup_skip_habits(tout, jsonb_build_array(jsonb_build_object('habit_id', hc1, 'day', today + 15)), today + 20, today + 23);
  exception when others then err := sqlerrm;
  end;
  select count(*) into rows_one from public.tm_habit_completions where habit_id = hc1 and date = today and skipped and value = 0;
  select count(*) into rows_two from public.tm_habit_completions where habit_id = hc1 and date = today - 1;
  r_undo := public.fam_trip_setup_undo(tc, 'orbit_habit_skip');
  select count(*) into rows_after_undo from public.tm_habit_completions where habit_id = hc1;
  select count(*) into rows_rls from public.tm_habit_completions where habit_id = hc1 and date = today + 15;
  perform pg_temp.become(u);
  -- adult path: two distinct days still work
  r_adult := public.fam_trip_setup_skip_habits(t, jsonb_build_array(
    jsonb_build_object('habit_id', ha, 'day', base + 3), jsonb_build_object('habit_id', ha, 'day', base + 4)), base, base + 11);
  select count(*) into adult_rows from public.tm_habit_completions where habit_id = ha and date in (base + 3, base + 4) and skipped;
  perform pg_temp.rec('AC9',
    err = 'none'
    and r_one = '{"created":1,"existing":0}'::jsonb and rows_one = 1
    and r_two->>'refused' = 'true' and rows_two = 0
    and r_out->>'refused' = 'true'
    and r_rls->>'refused' = 'true' and rows_rls = 0
    and r_undo = '{"undone":1,"changed":0}'::jsonb and rows_after_undo = 0
    and r_adult = '{"created":2,"existing":0}'::jsonb and adult_rows = 2,
    format('child one day(today, duplicated item)=%s rows=%s; child 2 days=%s rows_yesterday=%s; child day outside trip=%s; child in-trip day outside RLS window=%s rows=%s; child undo=%s rows_left=%s; adult 2 days=%s rows=%s; error=%s',
           r_one, rows_one, r_two, rows_two, r_out, r_rls, rows_rls, r_undo, rows_after_undo, r_adult, adult_rows, err));
end $$;

-- ---- result ------------------------------------------------------------------------------------
select pg_temp.admin();
select ac, ok, detail from probe_res order by ord;
rollback;
