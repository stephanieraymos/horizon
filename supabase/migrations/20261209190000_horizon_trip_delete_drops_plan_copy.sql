-- Deleting a plan removes its countdown copy in the same transaction (horizon#9 follow-up).
--
-- Horizon deleted the trip, then the fam_events copy in a second request; if that second
-- request failed the copy was orphaned and Solstice kept showing a "Vacation" for a plan
-- that no longer exists. fam_events.trip_id has no foreign key, so nothing cascaded.
--
-- Same rule as the app (FamilyEvent.isPlanCopy / EventsStore.deleteForTrip): the copy is
-- the linked, non-annual Vacation row. Any other linked row is a countdown the plan was
-- made FROM (an anniversary) and belongs to her: it is unlinked, never deleted.
-- Solstice only reads these rows (HorizonOverlayStore); The Glade does not use trip_id.

create or replace function public.fam_trips_drop_plan_copy()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from public.fam_events
   where trip_id = old.id and event_type = 'vacation' and not is_annual;
  update public.fam_events set trip_id = null where trip_id = old.id;
  return old;
end;
$$;

revoke all on function public.fam_trips_drop_plan_copy() from public, anon, authenticated;

drop trigger if exists fam_trips_drop_plan_copy on public.fam_trips;
create trigger fam_trips_drop_plan_copy
  after delete on public.fam_trips
  for each row execute function public.fam_trips_drop_plan_copy();
