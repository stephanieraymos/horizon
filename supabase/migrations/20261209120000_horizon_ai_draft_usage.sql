-- horizon#17 review: parse-reservation spends ANTHROPIC_API_KEY, and the family project allows
-- sign-up. The function already requires a family member (fam_current_family_id); this adds a
-- cheap per-user daily cap so one account cannot run the key dry.
create table if not exists public.fam_horizon_ai_usage (
  user_id uuid not null references auth.users(id) on delete cascade,
  day date not null default ((now() at time zone 'utc')::date),
  count integer not null default 0,
  primary key (user_id, day)
);

alter table public.fam_horizon_ai_usage enable row level security;

drop policy if exists fam_horizon_ai_usage_select_own on public.fam_horizon_ai_usage;
create policy fam_horizon_ai_usage_select_own on public.fam_horizon_ai_usage
  for select to authenticated using (user_id = auth.uid());

-- Read-only to the app; every write goes through the reserve function below.
revoke all on public.fam_horizon_ai_usage from anon, authenticated;
grant select on public.fam_horizon_ai_usage to authenticated;

-- Reserves one draft for the caller today. True = go ahead; false = not a family member
-- or today's allowance (40) is used. Atomic: the upsert's WHERE stops at the cap.
create or replace function public.fam_horizon_ai_draft_reserve()
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  uid uuid := auth.uid();
  reserved integer;
begin
  if uid is null or public.fam_current_family_id() is null then
    return false;
  end if;
  insert into public.fam_horizon_ai_usage as u (user_id, day, count)
  values (uid, (now() at time zone 'utc')::date, 1)
  on conflict (user_id, day) do update set count = u.count + 1
    where u.count < 40
  returning u.count into reserved;
  return reserved is not null;
end;
$$;

revoke execute on function public.fam_horizon_ai_draft_reserve() from public, anon;
grant execute on function public.fam_horizon_ai_draft_reserve() to authenticated;
