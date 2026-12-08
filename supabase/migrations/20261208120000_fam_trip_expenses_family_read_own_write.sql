-- horizon#7: family members READ every trip expense and WRITE (insert/update/delete)
-- only rows where logged_by is their own people.id. Admins keep everything. Anon nothing.
-- Splits already read family-wide through this table; splits, receipts, line items and
-- repayments stay admin-write.

drop policy if exists fam_trip_expenses_all on public.fam_trip_expenses;
drop policy if exists fam_trip_expenses_select on public.fam_trip_expenses;
drop policy if exists fam_trip_expenses_admin_write on public.fam_trip_expenses;
drop policy if exists fam_trip_expenses_own_insert on public.fam_trip_expenses;
drop policy if exists fam_trip_expenses_own_update on public.fam_trip_expenses;
drop policy if exists fam_trip_expenses_own_delete on public.fam_trip_expenses;

create policy fam_trip_expenses_select on public.fam_trip_expenses
  for select to authenticated
  using (exists (select 1 from public.fam_trips t
                 where t.id = fam_trip_expenses.trip_id and t.family_id = public.fam_current_family_id()));

create policy fam_trip_expenses_admin_write on public.fam_trip_expenses
  for all to authenticated
  using (public.fam_is_admin() and exists (select 1 from public.fam_trips t
                 where t.id = fam_trip_expenses.trip_id and t.family_id = public.fam_current_family_id()))
  with check (public.fam_is_admin() and exists (select 1 from public.fam_trips t
                 where t.id = fam_trip_expenses.trip_id and t.family_id = public.fam_current_family_id()));

create policy fam_trip_expenses_own_insert on public.fam_trip_expenses
  for insert to authenticated
  with check (logged_by = public.fam_my_member_id() and exists (select 1 from public.fam_trips t
                 where t.id = fam_trip_expenses.trip_id and t.family_id = public.fam_current_family_id()));

create policy fam_trip_expenses_own_update on public.fam_trip_expenses
  for update to authenticated
  using (logged_by = public.fam_my_member_id() and exists (select 1 from public.fam_trips t
                 where t.id = fam_trip_expenses.trip_id and t.family_id = public.fam_current_family_id()))
  with check (logged_by = public.fam_my_member_id() and exists (select 1 from public.fam_trips t
                 where t.id = fam_trip_expenses.trip_id and t.family_id = public.fam_current_family_id()));

create policy fam_trip_expenses_own_delete on public.fam_trip_expenses
  for delete to authenticated
  using (logged_by = public.fam_my_member_id() and exists (select 1 from public.fam_trips t
                 where t.id = fam_trip_expenses.trip_id and t.family_id = public.fam_current_family_id()));

revoke all on public.fam_trip_expenses from anon;
revoke truncate on public.fam_trip_expenses from authenticated;  -- TRUNCATE ignores RLS
grant select, insert, update, delete on public.fam_trip_expenses to authenticated;
