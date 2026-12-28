-- Cover photos are readable by the whole family again; everything else in trip-docs stays admins only.
--
-- fam_trip_private_admin_only (applied as 20261227074035) hid the whole bucket from a non-admin, cover photos
-- included. Covers live at <family id>/covers/<file>; documents live at <family id>/<trip id>/<file>.
-- A policy FOR ALL cannot be loosened for reads alone, so it is replaced by one per command. All are RESTRICTIVE:
-- the existing trip_docs_read / _insert / _delete policies still limit each family to its own folder, and writing
-- stays admins only, covers included.
-- Rollback: _rollback/20261227191000_trip_docs_covers_family_read_ROLLBACK.sql

set local lock_timeout = '5s';

drop policy trip_docs_admins_only on storage.objects;

create policy trip_docs_admins_read on storage.objects as restrictive for select to authenticated
  using (bucket_id <> 'trip-docs' or coalesce(public.fam_is_admin(), false)
         or coalesce((storage.foldername(name))[2] = 'covers', false));

create policy trip_docs_admins_insert on storage.objects as restrictive for insert to authenticated
  with check (bucket_id <> 'trip-docs' or coalesce(public.fam_is_admin(), false));

create policy trip_docs_admins_update on storage.objects as restrictive for update to authenticated
  using (bucket_id <> 'trip-docs' or coalesce(public.fam_is_admin(), false))
  with check (bucket_id <> 'trip-docs' or coalesce(public.fam_is_admin(), false));

create policy trip_docs_admins_delete on storage.objects as restrictive for delete to authenticated
  using (bucket_id <> 'trip-docs' or coalesce(public.fam_is_admin(), false));
