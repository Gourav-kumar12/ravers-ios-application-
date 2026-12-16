-- Offline Groups ("squads"): private group chats you make before a night out, that keep working without
-- internet. Online they use the Community group tables below; offline the phones carry messages to each
-- other over Wi-Fi / Bluetooth (signed with the nearby keys from 202612150001) and each author uploads
-- their own messages here when they're back online.
--
-- Builds on 202612130001_community.sql:
--   * community_groups.kind gains 'squad' (private, invite code only, up to 30 people).
--   * community_group_messages gains kind (text | image | sticker | location), media_path, sticker, lat,
--     lng and sent_at (when the author wrote it, which may be earlier than created_at for offline messages),
--     plus the author's nearby public key and signature (pk, sig) so phones can pass a message on offline and
--     every receiving phone can check it. The server stores them as given; phones verify them.
--     Existing rows are 'text' and keep working; existing clients ignore the new fields.
--   * Private storage bucket group-media: <group id>/<message id>.jpg, readable and writable only by members
--     of that group, JPEG up to 2 MB, no overwrite or delete.
--   * New: community_create_squad, community_send_item, community_member_of_media.
--   * Replaced with the same signatures (old behaviour kept): community_join_group (codes also join squads),
--     community_group (shows a squad's invite code), community_group_messages (returns the new fields),
--     community_my_groups (previews photos, stickers and locations).
-- Needs 202612150001_nearby_identity_keys.sql for offline identity. Plain ASCII on purpose.

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

alter table public.community_groups drop constraint if exists community_groups_kind_check;
alter table public.community_groups add constraint community_groups_kind_check
    check (kind in ('crew', 'ride', 'ticket', 'squad'));

alter table public.community_group_messages
    add column if not exists kind text not null default 'text',
    add column if not exists media_path text,
    add column if not exists sticker text,
    add column if not exists lat double precision,
    add column if not exists lng double precision,
    add column if not exists sent_at timestamptz,
    add column if not exists pk text,
    add column if not exists sig text;

alter table public.community_group_messages drop constraint if exists community_group_messages_proof_check;
alter table public.community_group_messages add constraint community_group_messages_proof_check
    check ((pk is null or pk ~ '^B[A-Za-z0-9+/]{86}=$') and (sig is null or sig ~ '^[A-Za-z0-9+/]{86}==$'));

alter table public.community_group_messages drop constraint if exists community_group_messages_body_check;
alter table public.community_group_messages add constraint community_group_messages_body_check
    check (char_length(body) <= 2000 and (kind <> 'text' or char_length(btrim(body)) >= 1));

alter table public.community_group_messages drop constraint if exists community_group_messages_kind_check;
alter table public.community_group_messages add constraint community_group_messages_kind_check
    check (kind in ('text', 'image', 'sticker', 'location'));

alter table public.community_group_messages drop constraint if exists community_group_messages_payload_check;
alter table public.community_group_messages add constraint community_group_messages_payload_check
    -- coalesce: a missing value must fail the check, not pass it as unknown.
    check (coalesce(
        (kind = 'text')
     or (kind = 'image' and media_path ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]jpg$')
     or (kind = 'sticker' and sticker ~ '^[a-z0-9_]{1,32}$')
     or (kind = 'location' and lat between -90 and 90 and lng between -180 and 180),
     false));

comment on column public.community_group_messages.sent_at is
    'COMMUNITY - When the author wrote it (offline messages are uploaded later). Null for older rows: use created_at.';

-- ---------------------------------------------------------------------------
-- Photos: private bucket, members of the group only
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('group-media', 'group-media', false, 2097152, array['image/jpeg'])
on conflict (id) do update
    set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- True when p_name is "<group id>/<uuid>.jpg" and the caller is in that group.
create or replace function community_private.member_of_media(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select case
        when p_name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.]jpg$'
        then community_private.is_member(split_part(p_name, '/', 1)::uuid)
        else false
    end;
$$;
revoke all on function community_private.member_of_media(text) from public, anon;
grant execute on function community_private.member_of_media(text) to authenticated;

drop policy if exists group_media_select on storage.objects;
create policy group_media_select on storage.objects for select to authenticated
    using (bucket_id = 'group-media' and community_private.member_of_media(name));

drop policy if exists group_media_insert on storage.objects;
create policy group_media_insert on storage.objects for insert to authenticated
    with check (bucket_id = 'group-media' and community_private.member_of_media(name));
-- No update or delete policy: a sent photo can't be swapped for another one.

-- ---------------------------------------------------------------------------
-- Create a squad
-- ---------------------------------------------------------------------------

create or replace function public.community_create_squad(p_name text, p_party text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_me uuid := community_private.actor();
    v_name text := community_private.clean(p_name, 40);
    v_id uuid;
    v_code text;
begin
    if v_name is null then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'name');
    end if;
    if p_party is not null and not community_private.live_party(p_party) then
        return jsonb_build_object('ok', false, 'code', 'PARTY_CLOSED');
    end if;
    insert into public.community_groups(kind, party_id, owner_id, name, is_open, max_members)
        values ('squad', p_party, v_me, v_name, false, 30)
        returning id, invite_code into v_id, v_code;
    insert into public.community_group_members(group_id, user_id, role) values (v_id, v_me, 'owner');
    return jsonb_build_object('ok', true, 'id', v_id, 'invite_code', v_code);
end;
$$;

-- ---------------------------------------------------------------------------
-- Join: a code now joins a crew or a squad (by id: open crews only, as before)
-- ---------------------------------------------------------------------------

create or replace function public.community_join_group(p_code text default null, p_group uuid default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_group public.community_groups%rowtype;
begin
    if p_code is not null then
        select * into v_group from public.community_groups g
         where g.kind in ('crew', 'squad') and g.invite_code = upper(btrim(p_code));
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
    return jsonb_build_object('ok', true, 'id', v_group.id, 'kind', v_group.kind);
end;
$$;

-- ---------------------------------------------------------------------------
-- One group with its members: squads show their invite code too
-- ---------------------------------------------------------------------------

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
               'invite_code', case when g.kind in ('crew', 'squad') then g.invite_code end, 'is_open', g.is_open,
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

-- ---------------------------------------------------------------------------
-- Messages: same as before plus kind, media_path, sticker, lat, lng, sent_at
-- ---------------------------------------------------------------------------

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
                   community_private.person(mm.sender_id) as sender,
                   mm.kind, mm.media_path, mm.sticker, mm.lat, mm.lng,
                   coalesce(mm.sent_at, mm.created_at) as sent_at, mm.pk, mm.sig
              from public.community_group_messages mm
             where mm.group_id = p_group
               and (p_before is null or mm.created_at < p_before)
               and not social_private.blocked_between(v_me, mm.sender_id)
             order by mm.created_at desc limit 100) x), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- My groups: previews say Photo / Sticker / Location for non-text messages
-- ---------------------------------------------------------------------------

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
                   (select case mm.kind
                               when 'image' then 'Photo'
                               when 'sticker' then 'Sticker'
                               when 'location' then 'Location'
                               else left(mm.body, 140) end
                      from public.community_group_messages mm
                     where mm.group_id = g.id and not social_private.blocked_between(v_me, mm.sender_id)
                     order by mm.created_at desc limit 1) as last_message
              from public.community_groups g
              join public.community_group_members me on me.group_id = g.id and me.user_id = v_me
              left join public.parties pa on pa.id = g.party_id) x), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Send any kind of message. Idempotent on p_id (an offline message uploaded twice is stored once).
-- ---------------------------------------------------------------------------

create or replace function public.community_send_item(
    p_group uuid, p_id uuid, p_kind text,
    p_body text default null, p_media_path text default null, p_sticker text default null,
    p_lat double precision default null, p_lng double precision default null,
    p_sent_at timestamptz default null, p_pk text default null, p_sig text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_me uuid := community_private.actor();
    v_body text;
    v_sent timestamptz := p_sent_at;
begin
    if p_id is null or p_group is null or p_kind is null
       or p_kind not in ('text', 'image', 'sticker', 'location') then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'kind');
    end if;
    if not exists (select 1 from public.community_group_members m where m.group_id = p_group and m.user_id = v_me) then
        return jsonb_build_object('ok', false, 'code', 'NOT_MEMBER');
    end if;
    if p_kind = 'text' then
        v_body := community_private.clean(p_body, 2000);
        if v_body is null then
            return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'body');
        end if;
    elsif p_kind = 'image' then
        -- The photo must already be uploaded into this group's folder.
        if p_media_path is null or split_part(p_media_path, '/', 1) <> p_group::text
           or not community_private.member_of_media(p_media_path)
           or not exists (select 1 from storage.objects o where o.bucket_id = 'group-media' and o.name = p_media_path) then
            return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'media_path');
        end if;
        v_body := coalesce(community_private.clean(p_body, 500), '');
    elsif p_kind = 'sticker' then
        if p_sticker is null or p_sticker !~ '^[a-z0-9_]{1,32}$' then
            return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'sticker');
        end if;
        v_body := '';
    else
        if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
            return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'location');
        end if;
        v_body := coalesce(community_private.clean(p_body, 120), '');
    end if;
    -- The phone's proof (see NearbyIdentity.swift): both or neither, well formed.
    if (p_pk is null) <> (p_sig is null)
       or (p_pk is not null and (p_pk !~ '^B[A-Za-z0-9+/]{86}=$' or p_sig !~ '^[A-Za-z0-9+/]{86}==$')) then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'sig');
    end if;
    -- Offline messages keep their own time, within reason.
    if v_sent is null or v_sent > now() + interval '5 minutes' or v_sent < now() - interval '7 days' then
        v_sent := now();
    end if;
    insert into public.community_group_messages(id, group_id, sender_id, body, kind, media_path, sticker, lat, lng, sent_at, pk, sig)
        values (p_id, p_group, v_me, v_body, p_kind,
                case when p_kind = 'image' then p_media_path end,
                case when p_kind = 'sticker' then p_sticker end,
                case when p_kind = 'location' then round(p_lat::numeric, 6)::double precision end,
                case when p_kind = 'location' then round(p_lng::numeric, 6)::double precision end,
                v_sent, p_pk, p_sig)
        on conflict (id) do nothing;
    update public.community_groups set last_message_at = now() where id = p_group;
    return jsonb_build_object('ok', true, 'id', p_id);
end;
$$;

revoke all on function public.community_create_squad(text, text) from public, anon;
revoke all on function public.community_send_item(uuid, uuid, text, text, text, text, double precision, double precision, timestamptz, text, text)
    from public, anon;
grant execute on function public.community_create_squad(text, text) to authenticated;
grant execute on function public.community_send_item(uuid, uuid, text, text, text, text, double precision, double precision, timestamptz, text, text)
    to authenticated;
