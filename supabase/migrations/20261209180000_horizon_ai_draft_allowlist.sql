-- horizon#17 round 2: a family row proves nothing (handle_new_user gives every new sign-up its own
-- family), so AI drafting is gated on an explicit allowlist of families, seeded with the owner's
-- only. A global ceiling of 200 drafts per UTC day caps the key's spend across every account.
create table if not exists public.fam_ai_allowed_families (
  family_id uuid primary key references public.fam_families(id) on delete cascade,
  note text,
  created_at timestamptz not null default now()
);

-- RLS on with no policies and no client grants: only SECURITY DEFINER functions read it.
alter table public.fam_ai_allowed_families enable row level security;
revoke all on public.fam_ai_allowed_families from public, anon, authenticated;

insert into public.fam_ai_allowed_families (family_id, note)
select family_id, 'owner family'
from public.people
where user_id = 'd41cf415-7b8a-4280-993f-23cb79637580' and family_id is not null
on conflict (family_id) do nothing;

-- Reserves one draft for the caller today. Returns
--   'ok'            go ahead (one draft counted)
--   'not_allowed'   signed out, or the caller's family is not on fam_ai_allowed_families
--   'global_limit'  200 drafts across everyone already today (UTC)
--   'user_limit'    the caller's own 40 for today are used
-- The advisory lock serialises reservations so the global sum cannot overshoot.
drop function if exists public.fam_horizon_ai_draft_reserve();
create function public.fam_horizon_ai_draft_reserve()
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  uid uuid := auth.uid();
  today date := (now() at time zone 'utc')::date;
  reserved integer;
begin
  if uid is null or not exists (
    select 1 from public.people p
    join public.fam_ai_allowed_families a on a.family_id = p.family_id
    where p.user_id = uid
  ) then
    return 'not_allowed';
  end if;

  perform pg_advisory_xact_lock(hashtext('fam_horizon_ai_draft_reserve'));
  if (select coalesce(sum(count), 0) from public.fam_horizon_ai_usage where day = today) >= 200 then
    return 'global_limit';
  end if;

  insert into public.fam_horizon_ai_usage as u (user_id, day, count)
  values (uid, today, 1)
  on conflict (user_id, day) do update set count = u.count + 1
    where u.count < 40
  returning u.count into reserved;
  return case when reserved is null then 'user_limit' else 'ok' end;
end;
$$;

revoke execute on function public.fam_horizon_ai_draft_reserve() from public, anon;
grant execute on function public.fam_horizon_ai_draft_reserve() to authenticated;
