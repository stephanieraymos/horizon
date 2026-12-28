-- ROLLBACK for 20261227190000_horizon_packing_each_quantity.sql
-- Every packing row and tick stays. Lost for good: quantities above 1, which copies belong together, template scope,
-- and who ticked what. "Each person" copies become separate one-person items, as before.
-- A Horizon build made for the new columns keeps working: it falls back to the old columns (PackingWrites).

begin;

set local lock_timeout = '5s';

drop function if exists public.fam_horizon_packing_tick(uuid, boolean);
drop function if exists public.fam_horizon_my_packing(uuid);
drop function if exists public.fam_horizon_my_packing_trips();
drop function if exists public.fam_horizon_packing_delete(uuid[]);
drop function if exists public.fam_horizon_packing_set(uuid[], text, uuid[], text, text, int);
drop function if exists public.fam_horizon__packing_place_task(uuid, boolean);
drop function if exists public.fam_horizon__packing_drop(uuid[]);

drop trigger if exists fam_trip_packing_stamp_upd on public.fam_trip_packing;
drop trigger if exists fam_trip_packing_stamp_ins on public.fam_trip_packing;
drop trigger if exists fam_trip_packing_detach_copy on public.fam_trip_packing;
drop function if exists public.fam_trip_packing_stamp_check();
drop function if exists public.fam_trip_packing_detach_copy();

-- Dropping a column drops its index and constraints.
alter table public.fam_trip_packing
  drop column if exists quantity, drop column if exists pack_group,
  drop column if exists checked_by, drop column if exists checked_at;
alter table public.fam_packing_template_items
  drop column if exists scope, drop column if exists quantity;

notify pgrst, 'reload schema';

commit;
