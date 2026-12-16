-- Reverses 202612140001_host_party_approval.sql (and removes the older draft of it, if that was ever run).
-- Deletes every host party request. Parties made from approved requests stay (they are ordinary parties),
-- and so do their team admins. The host-party-requests Storage bucket and its files are kept (Storage does
-- not allow deleting them from SQL); only its policies are removed. party_admin_set goes back to the
-- 202611260022 body.
begin;

do $$
begin
    if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
       and to_regclass('public.host_party_requests') is not null then
        begin
            alter publication supabase_realtime drop table public.host_party_requests;
        exception when undefined_object then null;
        end;
    end if;
end;
$$;

do $$
begin
    if to_regclass('storage.objects') is not null then
        drop policy if exists host_party_requests_select on storage.objects;
        drop policy if exists host_party_requests_insert on storage.objects;
        drop policy if exists host_party_requests_update on storage.objects;
        drop policy if exists host_party_requests_delete on storage.objects;
    end if;
end;
$$;

drop trigger if exists host_party_published on public.parties;
drop trigger if exists party_admins_cap on wallet.party_admins;

drop function if exists public.host_party_request_submit(jsonb);
drop function if exists public.host_party_requests_mine();
drop function if exists public.host_party_requests_list(text);
drop function if exists public.host_party_requests_list();          -- older draft
drop function if exists public.host_party_request_review(uuid, boolean, text);
drop function if exists public.host_party_organizer_totals();
drop function if exists public.host_party_is_admin();               -- older draft
drop function if exists wallet_private.host_party_published();
drop function if exists wallet_private.party_admins_cap();
drop function if exists wallet_private.host_party_actor();
drop function if exists wallet_private.host_party_text(jsonb, text, int, int);
drop function if exists wallet_private.host_party_int(jsonb, int, int);
drop function if exists wallet_private.host_party_bad(text);

drop table if exists public.host_party_requests;
drop table if exists public.host_party_admin_emails;                -- older draft

-- party_admin_set as in 202611260022_party_delete_team_check_ins.sql
create or replace function public.party_admin_set(p_eid int, p_email text, p_add boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_actor   uuid := auth.uid();
    v_problem text := wallet_private.role_caller_problem(v_actor);
    v_target  uuid;
    v_changed boolean;
begin
    if v_problem is not null then
        return wallet_private.err(v_problem);
    end if;
    if p_eid is null or p_add is null or nullif(btrim(p_email), '') is null then
        return wallet_private.err('BAD_REQUEST');
    end if;
    -- Super admins, and the party's own admins (they manage their team).
    if not wallet_private.is_party_admin(v_actor, p_eid) then
        return wallet_private.err('NOT_ADMIN');
    end if;
    if not exists (select 1 from wallet.events e where e.eid = p_eid) then
        return wallet_private.err('NOT_FOUND');
    end if;
    select u.id into v_target
      from auth.users u
     where lower(u.email) = lower(btrim(p_email)) and not coalesce(u.is_anonymous, false)
     order by u.email_confirmed_at nulls last, u.id
     limit 1;
    if v_target is null then
        return wallet_private.err('NO_SUCH_USER');
    end if;

    if p_add then
        insert into wallet.party_admins (eid, user_id, added_by) values (p_eid, v_target, v_actor)
        on conflict (eid, user_id) do nothing;
        v_changed := found;
    else
        delete from wallet.party_admins pa where pa.eid = p_eid and pa.user_id = v_target;
        v_changed := found;
    end if;
    if v_changed then
        insert into wallet.admin_role_log (actor, target, action)
        values (v_actor, v_target, case when p_add then 'party_add' else 'party_remove' end);
    end if;
    return jsonb_build_object('ok', true);
end;
$$;

commit;
