-- Run once as the trusted project operator, after the 20261116 migrations.
-- These are the two administrator emails explicitly requested by the owner.
-- Unregistered, anonymous or unverified accounts are never elevated.
begin;
insert into public.token_admins(user_id)
select id from auth.users
where lower(email) in ('gk082522@gmail.com','milindhero1342003@gmail.com')
  and email_confirmed_at is not null and not coalesce(is_anonymous,false)
on conflict do nothing;
commit;

-- Inspect this result: a missing account must sign in and verify its email first.
select requested.email, u.id as user_id,
       coalesce(u.email_confirmed_at is not null,false) as email_verified,
       a.user_id is not null as token_admin_enabled
from (values ('gk082522@gmail.com'),('milindhero1342003@gmail.com')) as requested(email)
left join auth.users u on lower(u.email)=requested.email
left join public.token_admins a on a.user_id=u.id;
