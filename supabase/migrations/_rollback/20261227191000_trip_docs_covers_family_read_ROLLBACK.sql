-- ROLLBACK for 20261227191000_trip_docs_covers_family_read.sql
-- Back to the single admins-only policy: a non-admin can no longer see cover photos.

begin;

set local lock_timeout = '5s';

drop policy if exists trip_docs_admins_read on storage.objects;
drop policy if exists trip_docs_admins_insert on storage.objects;
drop policy if exists trip_docs_admins_update on storage.objects;
drop policy if exists trip_docs_admins_delete on storage.objects;
create policy trip_docs_admins_only on storage.objects as restrictive for all to authenticated
  using (bucket_id <> 'trip-docs' or coalesce(public.fam_is_admin(), false))
  with check (bucket_id <> 'trip-docs' or coalesce(public.fam_is_admin(), false));

commit;
