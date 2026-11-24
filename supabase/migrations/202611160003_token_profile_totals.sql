begin;
alter table public.profiles add column if not exists token_balance bigint not null default 0;
alter table public.profiles add column if not exists token_reserved bigint not null default 0;
alter table public.profiles add column if not exists token_total_added bigint not null default 0;
alter table public.profiles add column if not exists token_total_sent bigint not null default 0;
alter table public.profiles add column if not exists token_total_received bigint not null default 0;
alter table public.profiles add column if not exists token_total_spent bigint not null default 0;
-- Guard against self-edits even if profiles has a table-wide UPDATE grant.
create or replace function public.guard_profile_token_totals() returns trigger
language plpgsql set search_path='' as $$
begin
 if current_user not in ('postgres','supabase_admin','service_role') then
  if tg_op='INSERT' then
   if (new.token_balance,new.token_reserved,new.token_total_added,new.token_total_sent,new.token_total_received,new.token_total_spent)
      is distinct from (0::bigint,0::bigint,0::bigint,0::bigint,0::bigint,0::bigint) then raise exception 'Token totals are managed by the wallet service.' using errcode='42501'; end if;
  elsif (new.token_balance,new.token_reserved,new.token_total_added,new.token_total_sent,new.token_total_received,new.token_total_spent)
    is distinct from (old.token_balance,old.token_reserved,old.token_total_added,old.token_total_sent,old.token_total_received,old.token_total_spent) then
   raise exception 'Token totals are managed by the wallet service.' using errcode='42501';
  end if;
 end if;
 return new;
end $$;
drop trigger if exists guard_profile_token_totals on public.profiles;
create trigger guard_profile_token_totals before insert or update on public.profiles for each row execute function public.guard_profile_token_totals();
create or replace function public.sync_profile_token_totals() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 update public.profiles set token_balance=new.balance,token_reserved=new.reserved,
 token_total_added=new.total_added,token_total_sent=new.total_sent,token_total_received=new.total_received,token_total_spent=new.total_spent
 where id=new.user_id;
 return new;
end $$;
drop trigger if exists sync_profile_token_totals on public.token_accounts;
create trigger sync_profile_token_totals after insert or update on public.token_accounts for each row execute function public.sync_profile_token_totals();
update public.profiles p set token_balance=a.balance,token_reserved=a.reserved,token_total_added=a.total_added,
 token_total_sent=a.total_sent,token_total_received=a.total_received,token_total_spent=a.total_spent from public.token_accounts a where p.id=a.user_id;
revoke all on function public.guard_profile_token_totals(),public.sync_profile_token_totals() from public,anon,authenticated;
create or replace view public.token_receiver_summary with(security_invoker=true) as
 select r.user_id,r.email,r.enabled,r.approved_by,r.updated_at,
 coalesce(a.balance,0) as balance,coalesce(a.reserved,0) as reserved,
 coalesce(a.total_received,0) as total_received,coalesce(a.total_added,0) as total_added,
 coalesce(a.total_sent,0) as total_sent,coalesce(a.total_spent,0) as total_spent
 from public.token_receiver_approvals r left join public.token_accounts a using(user_id);
revoke all on public.token_receiver_summary from public,anon,authenticated;
grant select on public.token_receiver_summary to service_role;
notify pgrst,'reload schema';
commit;
