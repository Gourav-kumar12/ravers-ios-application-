-- Community (iOS + Android share this live project).
--
-- What it adds
--   party_interest            who is Interested / Going to a party (one row per person and party)
--   party_social_counts       interested / going counts per party, kept by a trigger (safe to stream)
--   community_posts           event discussion, the city Buzz feed, Lost & Found
--   community_post_likes      likes on posts
--   community_groups          group chats: a crew for a party, a ride's riders, a ticket buyer + seller
--   community_group_members   who is in each group
--   community_group_messages  group chat messages (realtime)
--   community_rides           carpools (car / bike / cab) and travel together (train / bus / flight)
--   community_ride_requests   seat requests the driver accepts or declines
--   community_ticket_listings extra tickets people sell to other ravers
--
-- Security model
--   * Clients never write these tables directly: INSERT / UPDATE / DELETE are revoked. Every write goes
--     through a SECURITY DEFINER function below that checks the caller (signed in, confirmed 18+ through
--     social_private.is_adult), validates every field, and only touches the caller's own rows.
--   * Reads that show names go through functions too (they join profiles for display_name / avatar_path
--     only, never email or phone) and drop anyone the caller blocked or who blocked the caller.
--   * SELECT on the tables (with RLS) exists only so Supabase Realtime can tell the app "something changed";
--     the app then re-reads through the functions. Group messages, members and seat requests stream only to
--     the people allowed to see them.
--   * wallet_private.rate_limit() caps how fast one person can post, message, list or request.
--   * Reporting someone reuses public.report_partner (report + block); a block hides their posts,
--     listings, rides and messages from the reporter.
--
-- Reverse with 202612130001_community.down.sql.

begin;

-- Pre-flight: stop before changing anything if this database lacks what Community builds on.
do $$
declare
    v_need text[][] := array[
        array['social_private', 'is_adult'], array['social_private', 'blocked_between'],
        array['wallet_private', 'rate_limit']];
    i int;
begin
    if to_regclass('public.parties') is null or to_regclass('public.profiles') is null then
        raise exception 'Community needs public.parties and public.profiles';
    end if;
    for i in 1 .. array_length(v_need, 1) loop
        if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                        where n.nspname = v_need[i][1] and p.proname = v_need[i][2]) then
            raise exception 'Community needs %.%(): apply the earlier Partner / wallet migrations first', v_need[i][1], v_need[i][2];
        end if;
    end loop;
    if to_regnamespace('community_private') is not null then
        raise exception 'Community is already installed (schema community_private exists)';
    end if;
end;
$$;

create schema if not exists community_private;
revoke all on schema community_private from public, anon, authenticated;
grant usage on schema community_private to authenticated;

-- ===========================================================================
-- Tables
-- ===========================================================================

create table public.party_interest (
    user_id    uuid not null references auth.users(id) on delete cascade,
    party_id   text not null references public.parties(id) on delete cascade,
    status     text not null check (status in ('interested', 'going')),
    updated_at timestamptz not null default now(),
    primary key (user_id, party_id)
);
create index party_interest_party on public.party_interest(party_id, status);

create table public.party_social_counts (
    party_id   text primary key references public.parties(id) on delete cascade,
    interested integer not null default 0 check (interested >= 0),
    going      integer not null default 0 check (going >= 0),
    updated_at timestamptz not null default now()
);

create table public.community_posts (
    id         uuid primary key default gen_random_uuid(),
    author_id  uuid not null references auth.users(id) on delete cascade,
    kind       text not null check (kind in ('discussion', 'buzz', 'lost', 'found')),
    party_id   text references public.parties(id) on delete cascade,
    city       text not null default '' check (char_length(city) <= 60),
    category   text not null default 'general'
               check (category in ('general', 'tickets', 'venue', 'pricing', 'artist', 'travel')),
    body       text not null check (char_length(btrim(body)) between 1 and 1000),
    hidden     boolean not null default false,
    created_at timestamptz not null default now(),
    constraint community_posts_discussion_has_party check (kind <> 'discussion' or party_id is not null)
);
create index community_posts_party on public.community_posts(party_id, created_at desc) where not hidden;
create index community_posts_kind_city on public.community_posts(kind, city, created_at desc) where not hidden;
create index community_posts_author on public.community_posts(author_id, created_at desc);

create table public.community_post_likes (
    post_id    uuid not null references public.community_posts(id) on delete cascade,
    user_id    uuid not null references auth.users(id) on delete cascade,
    created_at timestamptz not null default now(),
    primary key (post_id, user_id)
);
create index community_post_likes_user on public.community_post_likes(user_id, created_at);

create table public.community_ticket_listings (
    id         uuid primary key default gen_random_uuid(),
    seller_id  uuid not null references auth.users(id) on delete cascade,
    party_id   text not null references public.parties(id) on delete cascade,
    tier_name  text not null check (char_length(btrim(tier_name)) between 1 and 40),
    quantity   integer not null check (quantity between 1 and 10),
    price_each integer not null check (price_each between 0 and 200000),
    note       text not null default '' check (char_length(note) <= 300),
    status     text not null default 'active' check (status in ('active', 'sold', 'withdrawn')),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);
create index community_listings_party on public.community_ticket_listings(party_id, created_at desc) where status = 'active';
create index community_listings_seller on public.community_ticket_listings(seller_id, created_at desc);

create table public.community_groups (
    id          uuid primary key default gen_random_uuid(),
    kind        text not null check (kind in ('crew', 'ride', 'ticket')),
    party_id    text references public.parties(id) on delete cascade,
    owner_id    uuid not null references auth.users(id) on delete cascade,
    name        text not null check (char_length(btrim(name)) between 1 and 60),
    is_open     boolean not null default false,
    max_members integer not null default 12 check (max_members between 2 and 30),
    invite_code text not null unique default upper(substr(md5(gen_random_uuid()::text), 1, 6)),
    listing_id  uuid references public.community_ticket_listings(id) on delete cascade,
    created_at  timestamptz not null default now(),
    last_message_at timestamptz,
    constraint community_groups_ticket_has_listing check (kind <> 'ticket' or listing_id is not null)
);
create index community_groups_party on public.community_groups(party_id, created_at desc);
create index community_groups_listing on public.community_groups(listing_id);

create table public.community_group_members (
    group_id  uuid not null references public.community_groups(id) on delete cascade,
    user_id   uuid not null references auth.users(id) on delete cascade,
    role      text not null default 'member' check (role in ('owner', 'member')),
    joined_at timestamptz not null default now(),
    primary key (group_id, user_id)
);
create index community_group_members_user on public.community_group_members(user_id);

create table public.community_group_messages (
    id         uuid primary key,
    group_id   uuid not null references public.community_groups(id) on delete cascade,
    sender_id  uuid not null references auth.users(id) on delete cascade,
    body       text not null check (char_length(btrim(body)) between 1 and 2000),
    created_at timestamptz not null default now()
);
create index community_group_messages_group on public.community_group_messages(group_id, created_at desc);
create index community_group_messages_sender on public.community_group_messages(sender_id, created_at);

create table public.community_rides (
    id         uuid primary key default gen_random_uuid(),
    driver_id  uuid not null references auth.users(id) on delete cascade,
    party_id   text not null references public.parties(id) on delete cascade,
    mode       text not null check (mode in ('car', 'bike', 'cab', 'train', 'bus', 'flight')),
    from_area  text not null check (char_length(btrim(from_area)) between 1 and 80),
    depart_at  timestamptz not null,
    seats      integer not null check (seats between 1 and 8),
    cost_share integer not null default 0 check (cost_share between 0 and 50000),
    note       text not null default '' check (char_length(note) <= 300),
    status     text not null default 'open' check (status in ('open', 'closed')),
    group_id   uuid references public.community_groups(id) on delete set null,
    created_at timestamptz not null default now()
);
create index community_rides_party on public.community_rides(party_id, depart_at) where status = 'open';
create index community_rides_driver on public.community_rides(driver_id, created_at desc);

create table public.community_ride_requests (
    ride_id    uuid not null references public.community_rides(id) on delete cascade,
    rider_id   uuid not null references auth.users(id) on delete cascade,
    status     text not null default 'pending' check (status in ('pending', 'accepted', 'declined', 'cancelled')),
    note       text not null default '' check (char_length(note) <= 200),
    created_at timestamptz not null default now(),
    decided_at timestamptz,
    primary key (ride_id, rider_id)
);
create index community_ride_requests_rider on public.community_ride_requests(rider_id, created_at);

comment on table public.party_interest is 'COMMUNITY - Who marked a party Interested or Going.';
comment on table public.party_social_counts is 'COMMUNITY - Interested / Going totals per party (trigger-maintained, streamable).';
comment on table public.community_posts is 'COMMUNITY - Event discussion, Buzz feed and Lost & Found posts.';
comment on table public.community_groups is 'COMMUNITY - Group chats: party crews, ride groups, ticket buyer + seller.';
comment on table public.community_rides is 'COMMUNITY - Carpools and travel-together offers for a party.';
comment on table public.community_ticket_listings is 'COMMUNITY - Extra tickets listed by ravers (person-to-person).';

-- ===========================================================================
-- Row level security (reads for Realtime only; no client writes)
-- ===========================================================================

alter table public.party_interest enable row level security;
alter table public.party_social_counts enable row level security;
alter table public.community_posts enable row level security;
alter table public.community_post_likes enable row level security;
alter table public.community_ticket_listings enable row level security;
alter table public.community_groups enable row level security;
alter table public.community_group_members enable row level security;
alter table public.community_group_messages enable row level security;
alter table public.community_rides enable row level security;
alter table public.community_ride_requests enable row level security;

revoke all on public.party_interest, public.party_social_counts, public.community_posts,
    public.community_post_likes, public.community_ticket_listings, public.community_groups,
    public.community_group_members, public.community_group_messages, public.community_rides,
    public.community_ride_requests from public, anon, authenticated;

grant select on public.party_interest, public.party_social_counts, public.community_posts,
    public.community_ticket_listings, public.community_groups, public.community_group_members,
    public.community_group_messages, public.community_rides, public.community_ride_requests to authenticated;

create function community_private.is_member(p_group uuid) returns boolean
language sql stable security definer set search_path = '' as $$
    select exists (select 1 from public.community_group_members m
        where m.group_id = p_group and m.user_id = auth.uid());
$$;

create policy party_interest_own on public.party_interest for select to authenticated
    using (user_id = auth.uid());
create policy party_social_counts_read on public.party_social_counts for select to authenticated
    using (true);
create policy community_posts_read on public.community_posts for select to authenticated
    using (not hidden and not social_private.blocked_between(auth.uid(), author_id));
create policy community_listings_read on public.community_ticket_listings for select to authenticated
    using (seller_id = auth.uid() or (status = 'active' and not social_private.blocked_between(auth.uid(), seller_id)));
create policy community_rides_read on public.community_rides for select to authenticated
    using (driver_id = auth.uid() or (status = 'open' and not social_private.blocked_between(auth.uid(), driver_id)));
create policy community_groups_read on public.community_groups for select to authenticated
    using (is_open or community_private.is_member(id));
create policy community_group_members_read on public.community_group_members for select to authenticated
    using (community_private.is_member(group_id));
create policy community_group_messages_read on public.community_group_messages for select to authenticated
    using (community_private.is_member(group_id) and not social_private.blocked_between(auth.uid(), sender_id));
create policy community_ride_requests_read on public.community_ride_requests for select to authenticated
    using (rider_id = auth.uid()
        or exists (select 1 from public.community_rides r where r.id = ride_id and r.driver_id = auth.uid()));

-- ===========================================================================
-- Rate limits (wallet_private.rate_limit: who column, time column, max rows, window seconds)
-- ===========================================================================

create trigger rate_limit before insert on public.party_interest
    for each row execute function wallet_private.rate_limit('user_id', 'updated_at', '60', '600');
create trigger rate_limit before insert on public.community_posts
    for each row execute function wallet_private.rate_limit('author_id', 'created_at', '10', '600');
create trigger rate_limit before insert on public.community_post_likes
    for each row execute function wallet_private.rate_limit('user_id', 'created_at', '120', '600');
create trigger rate_limit before insert on public.community_group_messages
    for each row execute function wallet_private.rate_limit('sender_id', 'created_at', '30', '60');
create trigger rate_limit before insert on public.community_groups
    for each row execute function wallet_private.rate_limit('owner_id', 'created_at', '15', '3600');
create trigger rate_limit before insert on public.community_rides
    for each row execute function wallet_private.rate_limit('driver_id', 'created_at', '10', '3600');
create trigger rate_limit before insert on public.community_ride_requests
    for each row execute function wallet_private.rate_limit('rider_id', 'created_at', '20', '600');
create trigger rate_limit before insert on public.community_ticket_listings
    for each row execute function wallet_private.rate_limit('seller_id', 'created_at', '10', '3600');

-- ===========================================================================
-- Interest counts trigger
-- ===========================================================================

create function community_private.recount_interest() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
    v_party text := coalesce(new.party_id, old.party_id);
begin
    insert into public.party_social_counts(party_id, interested, going, updated_at)
    select v_party,
           count(*) filter (where i.status = 'interested'),
           count(*) filter (where i.status = 'going'),
           now()
      from public.party_interest i where i.party_id = v_party
    on conflict (party_id) do update
       set interested = excluded.interested, going = excluded.going, updated_at = now();
    return null;
end;
$$;
create trigger recount after insert or update or delete on public.party_interest
    for each row execute function community_private.recount_interest();

-- ===========================================================================
-- Helpers
-- ===========================================================================

-- The caller, signed in and confirmed 18+. Raises otherwise.
create function community_private.actor() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
begin
    if v_me is null then
        raise exception 'Sign in again.' using errcode = '42501';
    end if;
    if not social_private.is_adult(v_me) then
        raise exception 'Confirm you are 18 or older to use Community.' using errcode = '42501', hint = 'NOT_ADULT';
    end if;
    return v_me;
end;
$$;

-- A party people can still plan for: published and not over yet.
create function community_private.live_party(p_party text) returns boolean
language sql stable security definer set search_path = '' as $$
    select exists (select 1 from public.parties p
        where p.id = p_party and p.status = 'published' and p.ends_at > now());
$$;

-- Public face of a person: name and photo path only.
create function community_private.person(p_user uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
    select jsonb_build_object(
        'id', p_user,
        'name', coalesce(nullif(btrim(p.display_name), ''), 'Raver'),
        'avatar_path', p.avatar_path)
      from (select p_user as id) u
      left join public.profiles p on p.id = u.id;
$$;

create function community_private.clean(p_text text, p_max integer) returns text
language sql immutable set search_path = '' as $$
    select nullif(left(btrim(regexp_replace(coalesce(p_text, ''), '[\x01-\x09\x0B-\x1F\x7F]', '', 'g')), p_max), '');
$$;

-- Adds someone to a group if there is room. Returns false when full.
create function community_private.add_member(p_group uuid, p_user uuid, p_role text default 'member')
returns boolean
language plpgsql security definer set search_path = '' as $$
declare
    v_max int;
    v_count int;
begin
    select g.max_members into v_max from public.community_groups g where g.id = p_group for update;
    if v_max is null then
        return false;
    end if;
    if exists (select 1 from public.community_group_members m where m.group_id = p_group and m.user_id = p_user) then
        return true;
    end if;
    select count(*) into v_count from public.community_group_members m where m.group_id = p_group;
    if v_count >= v_max then
        return false;
    end if;
    insert into public.community_group_members(group_id, user_id, role) values (p_group, p_user, p_role);
    return true;
end;
$$;

-- ===========================================================================
-- Party interest
-- ===========================================================================

-- Counts and the caller's own state for one party's community block.
create function public.party_social(p_party text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
begin
    return jsonb_build_object(
        'interested', coalesce((select c.interested from public.party_social_counts c where c.party_id = p_party), 0),
        'going', coalesce((select c.going from public.party_social_counts c where c.party_id = p_party), 0),
        'my_status', (select i.status from public.party_interest i where i.party_id = p_party and i.user_id = v_me),
        'discussion', (select count(*) from public.community_posts p
                        where p.party_id = p_party and p.kind = 'discussion' and not p.hidden),
        'crews', (select count(*) from public.community_groups g where g.party_id = p_party and g.kind = 'crew' and g.is_open),
        'rides', (select count(*) from public.community_rides r where r.party_id = p_party and r.status = 'open'),
        'listings', (select count(*) from public.community_ticket_listings l
                      where l.party_id = p_party and l.status = 'active'));
end;
$$;

-- Going / interested / discussion counts for a page of party cards, keyed by party id.
-- Capped at 100 ids a call; unknown ids are skipped.
create function public.party_social_list(p_parties text[]) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    if p_parties is null or cardinality(p_parties) = 0 then
        return '{}'::jsonb;
    end if;
    if cardinality(p_parties) > 100 then
        raise exception 'too many parties' using errcode = '22023';
    end if;
    return coalesce((
        select jsonb_object_agg(p.id, jsonb_build_object(
                   'interested', coalesce(c.interested, 0),
                   'going', coalesce(c.going, 0),
                   'discussion', (select count(*) from public.community_posts cp
                                   where cp.party_id = p.id and cp.kind = 'discussion' and not cp.hidden)))
          from public.parties p
          left join public.party_social_counts c on c.party_id = p.id
         where p.id = any(p_parties)), '{}'::jsonb);
end;
$$;

-- p_status: 'interested', 'going' or null (clear).
create function public.party_set_interest(p_party text, p_status text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
begin
    if p_status is null then
        delete from public.party_interest where user_id = v_me and party_id = p_party;
        return jsonb_build_object('ok', true);
    end if;
    if p_status not in ('interested', 'going') then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
    end if;
    if not community_private.live_party(p_party) then
        return jsonb_build_object('ok', false, 'code', 'PARTY_CLOSED');
    end if;
    insert into public.party_interest(user_id, party_id, status) values (v_me, p_party, p_status)
    on conflict (user_id, party_id) do update set status = excluded.status, updated_at = now();
    return jsonb_build_object('ok', true);
end;
$$;

-- ===========================================================================
-- Posts (discussion, buzz, lost & found)
-- ===========================================================================

-- Newest first. Filters are optional; p_before pages backwards.
create function public.community_feed(p_kind text, p_party text default null, p_city text default null,
    p_category text default null, p_before timestamptz default null, p_limit integer default 30)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
    v_city text := community_private.clean(p_city, 60);
begin
    if v_me is null then
        raise exception 'Sign in again.' using errcode = '42501';
    end if;
    return coalesce((
        select jsonb_agg(row_to_json(x) order by x.created_at desc)
          from (
            select p.id, p.kind, p.party_id, pa.name as party_name, p.city, p.category, p.body, p.created_at,
                   community_private.person(p.author_id) as author,
                   p.author_id = v_me as is_mine,
                   (select count(*) from public.community_post_likes l where l.post_id = p.id) as likes,
                   exists (select 1 from public.community_post_likes l where l.post_id = p.id and l.user_id = v_me) as liked
              from public.community_posts p
              left join public.parties pa on pa.id = p.party_id
             where not p.hidden
               and (p_kind is null or p.kind = p_kind or (p_kind = 'lostfound' and p.kind in ('lost', 'found')))
               and (p_party is null or p.party_id = p_party)
               and (v_city is null or p.city ilike v_city)
               and (p_category is null or p_category = 'all' or p.category = p_category)
               and (p_before is null or p.created_at < p_before)
               and not social_private.blocked_between(v_me, p.author_id)
             order by p.created_at desc
             limit greatest(1, least(coalesce(p_limit, 30), 50))
          ) x), '[]'::jsonb);
end;
$$;

-- Idempotent on p_id (a retry after a lost reply does not post twice).
create function public.community_post(p_id uuid, p_kind text, p_party text, p_city text, p_category text, p_body text)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_body text := community_private.clean(p_body, 1000);
    v_city text := coalesce(community_private.clean(p_city, 60), '');
    v_category text := coalesce(nullif(p_category, ''), 'general');
begin
    if p_id is null or p_kind not in ('discussion', 'buzz', 'lost', 'found') or v_body is null
       or v_category not in ('general', 'tickets', 'venue', 'pricing', 'artist', 'travel') then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
    end if;
    if exists (select 1 from public.community_posts p where p.id = p_id) then
        return jsonb_build_object('ok', exists (select 1 from public.community_posts p where p.id = p_id and p.author_id = v_me),
                                  'id', p_id);
    end if;
    if p_party is not null then
        if not exists (select 1 from public.parties pa where pa.id = p_party and pa.status = 'published') then
            return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
        end if;
        if v_city = '' then
            select pa.city into v_city from public.parties pa where pa.id = p_party;
        end if;
    elsif p_kind = 'discussion' then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
    end if;
    insert into public.community_posts(id, author_id, kind, party_id, city, category, body)
        values (p_id, v_me, p_kind, p_party, v_city, v_category, v_body);
    return jsonb_build_object('ok', true, 'id', p_id);
end;
$$;

create function public.community_delete_post(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
begin
    delete from public.community_posts where id = p_id and author_id = v_me;
    return jsonb_build_object('ok', found);
end;
$$;

create function public.community_toggle_like(p_post uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_author uuid;
begin
    select p.author_id into v_author from public.community_posts p where p.id = p_post and not p.hidden;
    if v_author is null or social_private.blocked_between(v_me, v_author) then
        return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
    end if;
    delete from public.community_post_likes where post_id = p_post and user_id = v_me;
    if not found then
        insert into public.community_post_likes(post_id, user_id) values (p_post, v_me);
        return jsonb_build_object('ok', true, 'liked', true);
    end if;
    return jsonb_build_object('ok', true, 'liked', false);
end;
$$;

-- ===========================================================================
-- Groups (crews, ride groups, ticket chats)
-- ===========================================================================

create function public.community_create_crew(p_party text, p_name text, p_open boolean default false)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_name text := community_private.clean(p_name, 60);
    v_id uuid;
    v_code text;
begin
    if v_name is null then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'name');
    end if;
    if not community_private.live_party(p_party) then
        return jsonb_build_object('ok', false, 'code', 'PARTY_CLOSED');
    end if;
    insert into public.community_groups(kind, party_id, owner_id, name, is_open, max_members)
        values ('crew', p_party, v_me, v_name, coalesce(p_open, false), 12)
        returning id, invite_code into v_id, v_code;
    insert into public.community_group_members(group_id, user_id, role) values (v_id, v_me, 'owner');
    return jsonb_build_object('ok', true, 'id', v_id, 'invite_code', v_code);
end;
$$;

-- Join with an invite code (any crew) or by id (open crews only).
create function public.community_join_group(p_code text default null, p_group uuid default null) returns jsonb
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

create function public.community_leave_group(p_group uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_owner uuid;
    v_next uuid;
begin
    select g.owner_id into v_owner from public.community_groups g where g.id = p_group;
    delete from public.community_group_members where group_id = p_group and user_id = v_me;
    if not found then
        return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
    end if;
    if v_owner = v_me then
        select m.user_id into v_next from public.community_group_members m
         where m.group_id = p_group order by m.joined_at limit 1;
        if v_next is null then
            delete from public.community_groups where id = p_group;
        else
            update public.community_groups set owner_id = v_next where id = p_group;
            update public.community_group_members set role = 'owner' where group_id = p_group and user_id = v_next;
        end if;
    end if;
    return jsonb_build_object('ok', true);
end;
$$;

-- Open crews for a party (or every live party in a city when p_party is null), plus whether I'm in.
create function public.community_crews(p_party text default null, p_city text default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
    v_city text := community_private.clean(p_city, 60);
begin
    if v_me is null then
        raise exception 'Sign in again.' using errcode = '42501';
    end if;
    return coalesce((
        select jsonb_agg(row_to_json(x) order by x.created_at desc) from (
            select g.id, g.name, g.party_id, pa.name as party_name, pa.starts_at as party_starts_at, pa.city,
                   g.max_members, g.created_at, g.is_open,
                   (select count(*) from public.community_group_members m where m.group_id = g.id) as members,
                   exists (select 1 from public.community_group_members m where m.group_id = g.id and m.user_id = v_me) as joined,
                   community_private.person(g.owner_id) as owner
              from public.community_groups g
              join public.parties pa on pa.id = g.party_id
             where g.kind = 'crew' and g.is_open and pa.status = 'published' and pa.ends_at > now()
               and (p_party is null or g.party_id = p_party)
               and (v_city is null or pa.city ilike v_city)
               and not social_private.blocked_between(v_me, g.owner_id)
             order by g.created_at desc limit 50) x), '[]'::jsonb);
end;
$$;

-- Every group I'm in, latest activity first.
create function public.community_my_groups() returns jsonb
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

-- One group with its members (members only).
create function public.community_group(p_group uuid) returns jsonb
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

create function public.community_group_messages(p_group uuid, p_before timestamptz default null) returns jsonb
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

-- Idempotent on p_id.
create function public.community_send(p_group uuid, p_id uuid, p_body text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_body text := community_private.clean(p_body, 2000);
begin
    if p_id is null or v_body is null then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
    end if;
    if not exists (select 1 from public.community_group_members m where m.group_id = p_group and m.user_id = v_me) then
        return jsonb_build_object('ok', false, 'code', 'NOT_MEMBER');
    end if;
    insert into public.community_group_messages(id, group_id, sender_id, body)
        values (p_id, p_group, v_me, v_body)
        on conflict (id) do nothing;
    update public.community_groups set last_message_at = now() where id = p_group;
    return jsonb_build_object('ok', true, 'id', p_id);
end;
$$;

-- ===========================================================================
-- Rides (carpools, travel together)
-- ===========================================================================

create function public.community_rides(p_party text default null, p_city text default null,
    p_modes text[] default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
    v_city text := community_private.clean(p_city, 60);
begin
    if v_me is null then
        raise exception 'Sign in again.' using errcode = '42501';
    end if;
    return coalesce((
        select jsonb_agg(row_to_json(x) order by x.created_at desc) from (
            select r.id, r.party_id, pa.name as party_name, pa.venue, pa.city, r.mode, r.from_area, r.depart_at,
                   r.seats, r.cost_share, r.note, r.status, r.created_at, r.group_id,
                   r.driver_id = v_me as is_mine,
                   community_private.person(r.driver_id) as driver,
                   (select count(*) from public.community_ride_requests q
                     where q.ride_id = r.id and q.status = 'accepted') as taken,
                   (select count(*) from public.community_ride_requests q
                     where q.ride_id = r.id and q.status = 'pending' and r.driver_id = v_me) as pending,
                   (select q.status from public.community_ride_requests q
                     where q.ride_id = r.id and q.rider_id = v_me) as my_request
              from public.community_rides r
              join public.parties pa on pa.id = r.party_id
             where (r.status = 'open' or r.driver_id = v_me)
               and pa.ends_at > now()
               and (p_party is null or r.party_id = p_party)
               and (v_city is null or pa.city ilike v_city)
               and (p_modes is null or r.mode = any(p_modes))
               and not social_private.blocked_between(v_me, r.driver_id)
             order by r.created_at desc limit 50) x), '[]'::jsonb);
end;
$$;

create function public.community_offer_ride(p_party text, p_mode text, p_from text, p_depart_at timestamptz,
    p_seats integer, p_cost_share integer default 0, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_from text := community_private.clean(p_from, 80);
    v_party public.parties%rowtype;
    v_group uuid;
    v_id uuid;
begin
    select * into v_party from public.parties pa where pa.id = p_party;
    if v_party.id is null or not community_private.live_party(p_party) then
        return jsonb_build_object('ok', false, 'code', 'PARTY_CLOSED');
    end if;
    if p_mode not in ('car', 'bike', 'cab', 'train', 'bus', 'flight') then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'mode');
    end if;
    if v_from is null then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'from');
    end if;
    if p_seats is null or p_seats < 1 or p_seats > 8 then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'seats');
    end if;
    if p_depart_at is null or p_depart_at < now() - interval '1 hour' or p_depart_at > v_party.ends_at then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'depart_at');
    end if;
    if coalesce(p_cost_share, 0) < 0 or coalesce(p_cost_share, 0) > 50000 then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'cost_share');
    end if;
    insert into public.community_groups(kind, party_id, owner_id, name, is_open, max_members)
        values ('ride', p_party, v_me, left(initcap(p_mode) || ' from ' || v_from, 60), false, p_seats + 1)
        returning id into v_group;
    insert into public.community_group_members(group_id, user_id, role) values (v_group, v_me, 'owner');
    insert into public.community_rides(driver_id, party_id, mode, from_area, depart_at, seats, cost_share, note, group_id)
        values (v_me, p_party, p_mode, v_from, p_depart_at, p_seats, coalesce(p_cost_share, 0),
                coalesce(community_private.clean(p_note, 300), ''), v_group)
        returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id, 'group_id', v_group);
end;
$$;

-- Rider asks for a seat (or cancels their request with p_cancel).
create function public.community_request_seat(p_ride uuid, p_note text default null, p_cancel boolean default false)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_ride public.community_rides%rowtype;
begin
    select * into v_ride from public.community_rides r where r.id = p_ride;
    if v_ride.id is null or social_private.blocked_between(v_me, v_ride.driver_id) then
        return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
    end if;
    if v_ride.driver_id = v_me then
        return jsonb_build_object('ok', false, 'code', 'OWN_RIDE');
    end if;
    if coalesce(p_cancel, false) then
        update public.community_ride_requests set status = 'cancelled', decided_at = now()
         where ride_id = p_ride and rider_id = v_me and status in ('pending', 'accepted');
        if v_ride.group_id is not null then
            delete from public.community_group_members where group_id = v_ride.group_id and user_id = v_me;
        end if;
        return jsonb_build_object('ok', true);
    end if;
    if v_ride.status <> 'open' or not community_private.live_party(v_ride.party_id) then
        return jsonb_build_object('ok', false, 'code', 'CLOSED');
    end if;
    insert into public.community_ride_requests(ride_id, rider_id, note)
        values (p_ride, v_me, coalesce(community_private.clean(p_note, 200), ''))
    on conflict (ride_id, rider_id) do update
        set status = 'pending', note = excluded.note, created_at = now(), decided_at = null
        where public.community_ride_requests.status in ('declined', 'cancelled');
    return jsonb_build_object('ok', true);
end;
$$;

-- Driver: the seat requests on one of their rides.
create function public.community_ride_requests(p_ride uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
begin
    if v_me is null or not exists (select 1 from public.community_rides r where r.id = p_ride and r.driver_id = v_me) then
        return '[]'::jsonb;
    end if;
    return coalesce((
        select jsonb_agg(row_to_json(x) order by x.created_at) from (
            select q.rider_id, q.status, q.note, q.created_at, community_private.person(q.rider_id) as rider
              from public.community_ride_requests q
             where q.ride_id = p_ride and q.status in ('pending', 'accepted')
               and not social_private.blocked_between(v_me, q.rider_id)) x), '[]'::jsonb);
end;
$$;

create function public.community_answer_seat(p_ride uuid, p_rider uuid, p_accept boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_ride public.community_rides%rowtype;
    v_taken int;
begin
    select * into v_ride from public.community_rides r where r.id = p_ride and r.driver_id = v_me for update;
    if v_ride.id is null then
        return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
    end if;
    if not exists (select 1 from public.community_ride_requests q
                    where q.ride_id = p_ride and q.rider_id = p_rider and q.status in ('pending', 'accepted')) then
        return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
    end if;
    if not coalesce(p_accept, false) then
        update public.community_ride_requests set status = 'declined', decided_at = now()
         where ride_id = p_ride and rider_id = p_rider;
        if v_ride.group_id is not null then
            delete from public.community_group_members where group_id = v_ride.group_id and user_id = p_rider;
        end if;
        return jsonb_build_object('ok', true);
    end if;
    select count(*) into v_taken from public.community_ride_requests q
     where q.ride_id = p_ride and q.status = 'accepted' and q.rider_id <> p_rider;
    if v_taken >= v_ride.seats then
        return jsonb_build_object('ok', false, 'code', 'FULL');
    end if;
    update public.community_ride_requests set status = 'accepted', decided_at = now()
     where ride_id = p_ride and rider_id = p_rider;
    if v_ride.group_id is not null then
        perform community_private.add_member(v_ride.group_id, p_rider);
    end if;
    return jsonb_build_object('ok', true);
end;
$$;

create function public.community_close_ride(p_ride uuid, p_open boolean default false) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
begin
    update public.community_rides set status = case when coalesce(p_open, false) then 'open' else 'closed' end
     where id = p_ride and driver_id = v_me;
    return jsonb_build_object('ok', found);
end;
$$;

-- ===========================================================================
-- Extra tickets
-- ===========================================================================

-- p_sort: 'newest' (default), 'price', 'date'.
create function public.community_listings(p_party text default null, p_city text default null,
    p_sort text default 'newest') returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
    v_city text := community_private.clean(p_city, 60);
begin
    if v_me is null then
        raise exception 'Sign in again.' using errcode = '42501';
    end if;
    return coalesce((
        select jsonb_agg(row_to_json(x) order by
                   case when p_sort = 'price' then x.price_each end asc nulls last,
                   case when p_sort = 'date' then x.party_starts_at end asc nulls last,
                   x.created_at desc) from (
            select l.id, l.party_id, pa.name as party_name, pa.venue, pa.city, pa.starts_at as party_starts_at,
                   l.tier_name, l.quantity, l.price_each, l.note, l.status, l.created_at,
                   l.seller_id = v_me as is_mine,
                   community_private.person(l.seller_id) as seller
              from public.community_ticket_listings l
              join public.parties pa on pa.id = l.party_id
             where (l.status = 'active' or l.seller_id = v_me)
               and pa.ends_at > now()
               and (p_party is null or l.party_id = p_party)
               and (v_city is null or pa.city ilike v_city)
               and not social_private.blocked_between(v_me, l.seller_id)
             order by l.created_at desc limit 60) x), '[]'::jsonb);
end;
$$;

create function public.community_list_ticket(p_party text, p_tier text, p_quantity integer, p_price_each integer,
    p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_tier text := community_private.clean(p_tier, 40);
    v_id uuid;
begin
    if not community_private.live_party(p_party) then
        return jsonb_build_object('ok', false, 'code', 'PARTY_CLOSED');
    end if;
    if v_tier is null then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'tier');
    end if;
    if p_quantity is null or p_quantity < 1 or p_quantity > 10 then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'quantity');
    end if;
    if p_price_each is null or p_price_each < 0 or p_price_each > 200000 then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', 'price');
    end if;
    insert into public.community_ticket_listings(seller_id, party_id, tier_name, quantity, price_each, note)
        values (v_me, p_party, v_tier, p_quantity, p_price_each, coalesce(community_private.clean(p_note, 300), ''))
        returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;

-- Seller marks a listing sold, withdrawn or active again.
create function public.community_set_listing(p_id uuid, p_status text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
begin
    if p_status not in ('active', 'sold', 'withdrawn') then
        return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
    end if;
    update public.community_ticket_listings set status = p_status, updated_at = now()
     where id = p_id and seller_id = v_me;
    return jsonb_build_object('ok', found);
end;
$$;

-- Buyer opens (or reopens) a private chat with the seller about one listing.
create function public.community_contact_seller(p_listing uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_listing public.community_ticket_listings%rowtype;
    v_party text;
    v_group uuid;
begin
    select * into v_listing from public.community_ticket_listings l where l.id = p_listing;
    if v_listing.id is null or v_listing.status <> 'active' or social_private.blocked_between(v_me, v_listing.seller_id) then
        return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
    end if;
    if v_listing.seller_id = v_me then
        return jsonb_build_object('ok', false, 'code', 'OWN_LISTING');
    end if;
    select g.id into v_group from public.community_groups g
      join public.community_group_members m on m.group_id = g.id and m.user_id = v_me
     where g.kind = 'ticket' and g.listing_id = p_listing limit 1;
    if v_group is not null then
        return jsonb_build_object('ok', true, 'id', v_group);
    end if;
    select pa.name into v_party from public.parties pa where pa.id = v_listing.party_id;
    -- The buyer starts the chat, so it counts against the buyer's rate limit, not the seller's.
    insert into public.community_groups(kind, party_id, owner_id, name, is_open, max_members, listing_id)
        values ('ticket', v_listing.party_id, v_me,
                left(v_listing.tier_name || ' - ' || coalesce(v_party, 'Ticket'), 60), false, 2, p_listing)
        returning id into v_group;
    insert into public.community_group_members(group_id, user_id, role)
        values (v_group, v_me, 'owner'), (v_group, v_listing.seller_id, 'member');
    return jsonb_build_object('ok', true, 'id', v_group);
end;
$$;

-- ===========================================================================
-- Leaderboard (last 30 days): post 2, like received 1, ride offered 5, crew started 3, seat given 2
-- ===========================================================================

create function public.community_leaderboard(p_city text default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
    v_city text := community_private.clean(p_city, 60);
    v_since timestamptz := now() - interval '30 days';
begin
    if v_me is null then
        raise exception 'Sign in again.' using errcode = '42501';
    end if;
    return coalesce((
        select jsonb_agg(row_to_json(x) order by x.points desc, x.user_id) from (
            select s.user_id, sum(s.pts)::int as points, community_private.person(s.user_id) as person,
                   s.user_id = v_me as is_me
              from (
                select p.author_id as user_id, 2 as pts from public.community_posts p
                 where p.created_at > v_since and not p.hidden and (v_city is null or p.city ilike v_city)
                union all
                select p.author_id, 1 from public.community_post_likes l
                  join public.community_posts p on p.id = l.post_id
                 where l.created_at > v_since and l.user_id <> p.author_id and (v_city is null or p.city ilike v_city)
                union all
                select r.driver_id, 5 from public.community_rides r join public.parties pa on pa.id = r.party_id
                 where r.created_at > v_since and (v_city is null or pa.city ilike v_city)
                union all
                select r.driver_id, 2 from public.community_ride_requests q
                  join public.community_rides r on r.id = q.ride_id join public.parties pa on pa.id = r.party_id
                 where q.status = 'accepted' and q.decided_at > v_since and (v_city is null or pa.city ilike v_city)
                union all
                select g.owner_id, 3 from public.community_groups g join public.parties pa on pa.id = g.party_id
                 where g.kind = 'crew' and g.created_at > v_since and (v_city is null or pa.city ilike v_city)
              ) s
             where not social_private.blocked_between(v_me, s.user_id)
             group by s.user_id
             order by points desc, s.user_id
             limit 25) x), '[]'::jsonb);
end;
$$;

-- ===========================================================================
-- Grants
-- ===========================================================================

revoke all on all functions in schema community_private from public, anon;
grant execute on function community_private.is_member(uuid) to authenticated;

revoke all on function public.party_social(text), public.party_social_list(text[]), public.party_set_interest(text, text),
    public.community_feed(text, text, text, text, timestamptz, integer),
    public.community_post(uuid, text, text, text, text, text), public.community_delete_post(uuid),
    public.community_toggle_like(uuid), public.community_create_crew(text, text, boolean),
    public.community_join_group(text, uuid), public.community_leave_group(uuid),
    public.community_crews(text, text), public.community_my_groups(), public.community_group(uuid),
    public.community_group_messages(uuid, timestamptz), public.community_send(uuid, uuid, text),
    public.community_rides(text, text, text[]),
    public.community_offer_ride(text, text, text, timestamptz, integer, integer, text),
    public.community_request_seat(uuid, text, boolean), public.community_ride_requests(uuid),
    public.community_answer_seat(uuid, uuid, boolean), public.community_close_ride(uuid, boolean),
    public.community_listings(text, text, text),
    public.community_list_ticket(text, text, integer, integer, text), public.community_set_listing(uuid, text),
    public.community_contact_seller(uuid), public.community_leaderboard(text)
    from public, anon;

grant execute on function public.party_social(text), public.party_social_list(text[]), public.party_set_interest(text, text),
    public.community_feed(text, text, text, text, timestamptz, integer),
    public.community_post(uuid, text, text, text, text, text), public.community_delete_post(uuid),
    public.community_toggle_like(uuid), public.community_create_crew(text, text, boolean),
    public.community_join_group(text, uuid), public.community_leave_group(uuid),
    public.community_crews(text, text), public.community_my_groups(), public.community_group(uuid),
    public.community_group_messages(uuid, timestamptz), public.community_send(uuid, uuid, text),
    public.community_rides(text, text, text[]),
    public.community_offer_ride(text, text, text, timestamptz, integer, integer, text),
    public.community_request_seat(uuid, text, boolean), public.community_ride_requests(uuid),
    public.community_answer_seat(uuid, uuid, boolean), public.community_close_ride(uuid, boolean),
    public.community_listings(text, text, text),
    public.community_list_ticket(text, text, integer, integer, text), public.community_set_listing(uuid, text),
    public.community_contact_seller(uuid), public.community_leaderboard(text)
    to authenticated;

-- ===========================================================================
-- Realtime (RLS above decides who receives each change)
-- ===========================================================================

do $$
begin
    if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
        alter publication supabase_realtime add table
            public.party_social_counts, public.community_posts, public.community_ticket_listings,
            public.community_rides, public.community_ride_requests, public.community_groups,
            public.community_group_messages;
    end if;
end;
$$;

commit;
