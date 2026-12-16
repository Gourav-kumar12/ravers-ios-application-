-- Undo 202612150002_offline_groups.sql. Plain ASCII.
-- Deletes squads and every photo / sticker / location message (their columns go away), restores the
-- original Community functions and checks. Uploaded photos stay in storage (delete the group-media
-- bucket's files from the dashboard if wanted); the bucket is left in place but no one can read it.

drop function if exists public.community_send_item(uuid, uuid, text, text, text, text, double precision, double precision, timestamptz, text, text);
drop function if exists public.community_create_squad(text, text);
drop policy if exists group_media_select on storage.objects;
drop policy if exists group_media_insert on storage.objects;
drop function if exists community_private.member_of_media(text);

delete from public.community_group_messages where kind <> 'text';
delete from public.community_groups where kind = 'squad';

alter table public.community_group_messages drop constraint if exists community_group_messages_proof_check;
alter table public.community_group_messages drop constraint if exists community_group_messages_payload_check;
alter table public.community_group_messages drop constraint if exists community_group_messages_kind_check;
alter table public.community_group_messages drop constraint if exists community_group_messages_body_check;
alter table public.community_group_messages
    drop column if exists kind, drop column if exists media_path, drop column if exists sticker,
    drop column if exists lat, drop column if exists lng, drop column if exists sent_at,
    drop column if exists pk, drop column if exists sig;
alter table public.community_group_messages add constraint community_group_messages_body_check
    check (char_length(btrim(body)) between 1 and 2000);

alter table public.community_groups drop constraint if exists community_groups_kind_check;
alter table public.community_groups add constraint community_groups_kind_check check (kind in ('crew', 'ride', 'ticket'));

-- Original functions from 202612130001_community.sql:
create or replace function public.community_join_group(p_code text default null, p_group uuid default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_group public.community_groups%rowtype;
begin
    if p_code is not null then
        select * into v_group from public.community_groups g
         where g.kind = 'crew' and g.invite_code = upper(btrim(p_code));
    elsif p_group is not null then
        select * into v_group from public.community_groups g where g.id = p_group and g.kind = 'crew' and g.is_open;
    end if;
    if v_group.id is null then
        return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
    end if;
    if social_private.blocked_between(v_me, v_group.owner_id) then
        return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
    end if;
    if v_group.party_id is not null and not community_private.live_party(v_group.party_id) then
        return jsonb_build_object('ok', false, 'code', 'PARTY_CLOSED');
    end if;
    if not community_private.add_member(v_group.id, v_me) then
        return jsonb_build_object('ok', false, 'code', 'FULL');
    end if;
    return jsonb_build_object('ok', true, 'id', v_group.id);
end;
$$;

create or replace function public.community_my_groups() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
begin
    if v_me is null then
        raise exception 'Sign in again.' using errcode = '42501';
    end if;
    return coalesce((
        select jsonb_agg(row_to_json(x) order by coalesce(x.last_message_at, x.created_at) desc) from (
            select g.id, g.kind, g.name, g.party_id, pa.name as party_name, g.invite_code, g.is_open,
                   g.owner_id = v_me as is_owner, g.max_members, g.created_at, g.last_message_at,
                   (select count(*) from public.community_group_members m where m.group_id = g.id) as members,
                   (select left(mm.body, 140) from public.community_group_messages mm
                     where mm.group_id = g.id and not social_private.blocked_between(v_me, mm.sender_id)
                     order by mm.created_at desc limit 1) as last_message
              from public.community_groups g
              join public.community_group_members me on me.group_id = g.id and me.user_id = v_me
              left join public.parties pa on pa.id = g.party_id) x), '[]'::jsonb);
end;
$$;

create or replace function public.community_group(p_group uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
    v_out jsonb;
begin
    if v_me is null or not exists (select 1 from public.community_group_members m
                                    where m.group_id = p_group and m.user_id = v_me) then
        return jsonb_build_object('ok', false, 'code', 'NOT_MEMBER');
    end if;
    select jsonb_build_object('ok', true, 'group', jsonb_build_object(
               'id', g.id, 'kind', g.kind, 'name', g.name, 'party_id', g.party_id, 'party_name', pa.name,
               'invite_code', case when g.kind = 'crew' then g.invite_code end, 'is_open', g.is_open,
               'is_owner', g.owner_id = v_me, 'max_members', g.max_members,
               'members', (select coalesce(jsonb_agg(community_private.person(m.user_id) || jsonb_build_object('role', m.role)
                                                     order by m.joined_at), '[]'::jsonb)
                             from public.community_group_members m where m.group_id = g.id)))
      into v_out
      from public.community_groups g left join public.parties pa on pa.id = g.party_id
     where g.id = p_group;
    return v_out;
end;
$$;

create or replace function public.community_group_messages(p_group uuid, p_before timestamptz default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
begin
    if v_me is null or not exists (select 1 from public.community_group_members m
                                    where m.group_id = p_group and m.user_id = v_me) then
        raise exception 'Join this group to read it.' using errcode = '42501', hint = 'NOT_MEMBER';
    end if;
    return coalesce((
        select jsonb_agg(row_to_json(x) order by x.created_at) from (
            select mm.id, mm.body, mm.created_at, mm.sender_id = v_me as is_mine,
                   community_private.person(mm.sender_id) as sender
              from public.community_group_messages mm
             where mm.group_id = p_group
               and (p_before is null or mm.created_at < p_before)
               and not social_private.blocked_between(v_me, mm.sender_id)
             order by mm.created_at desc limit 100) x), '[]'::jsonb);
end;
$$;

