-- Trip Mode (horizon#22), phase 1: a member's own early start / early end for one trip.
-- Already applied to the family project (ihvljgwfslxorxsorzpi); mirrored here.
-- One row per (user, trip). RLS is own-row. At least one of starts_on / ends_on is set.

create table if not exists public.fam_trip_mode_overrides (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  trip_id uuid not null references public.fam_trips(id) on delete cascade,
  starts_on date,
  ends_on date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint fam_trip_mode_overrides_one_per_trip unique (user_id, trip_id),
  constraint fam_trip_mode_overrides_has_change check (starts_on is not null or ends_on is not null)
);

create index if not exists fam_trip_mode_overrides_trip_idx on public.fam_trip_mode_overrides (trip_id);

alter table public.fam_trip_mode_overrides enable row level security;

create policy fam_trip_mode_overrides_select_own on public.fam_trip_mode_overrides
  for select to authenticated using (user_id = (select auth.uid()));

create policy fam_trip_mode_overrides_insert_own on public.fam_trip_mode_overrides
  for insert to authenticated
  with check (user_id = (select auth.uid())
    and exists (select 1 from public.fam_trips t where t.id = trip_id and t.family_id = public.fam_current_family_id()));

create policy fam_trip_mode_overrides_update_own on public.fam_trip_mode_overrides
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid())
    and exists (select 1 from public.fam_trips t where t.id = trip_id and t.family_id = public.fam_current_family_id()));

create policy fam_trip_mode_overrides_delete_own on public.fam_trip_mode_overrides
  for delete to authenticated using (user_id = (select auth.uid()));

create trigger fam_trip_mode_overrides_updated_at before update on public.fam_trip_mode_overrides
  for each row execute function public.fam_set_updated_at();

grant select, insert, update, delete on public.fam_trip_mode_overrides to authenticated;
revoke all on public.fam_trip_mode_overrides from anon;
revoke truncate, references, trigger on public.fam_trip_mode_overrides from authenticated;
