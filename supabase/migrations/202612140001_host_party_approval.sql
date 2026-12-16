-- Host a party: organizers ask, a super admin approves into a DRAFT party, then finishes and publishes it.
--
-- Flow
--   1. An organizer (any signed-in, non-anonymous account) sends a request with
--      public.host_party_request_submit(p_request). Photos go to the private Storage bucket
--      'host-party-requests' under '<their user id>/...'.
--   2. A super admin (public.is_party_editor()) lists requests (host_party_requests_list) and reviews one
--      (host_party_request_review). Reject: the request is closed with a note. Approve: a DRAFT row is made in
--      public.parties from the request (nothing is published, no tickets can be bought yet).
--   3. The super admin finishes the draft in the app's existing party editor (public.party_save: poster,
--      lineup, prices, ...) and publishes it with the existing public.party_set_status(id, 'published').
--   4. When that party becomes published (trigger on public.parties), the request becomes 'published', the
--      party's wallet.events row is made if it is missing (wallet_private.party_sync, the same call
--      party_set_status makes right after its UPDATE; party_sync is an upsert so nothing is inserted twice)
--      and the organizer is added to the party's team (wallet.party_admins, the table party_admin_set
--      writes), so they can take Rave Token payments, check guests in and manage the team.
--
-- Receivers cap: a party has at most 4 team admins (rows in wallet.party_admins) besides its organizer (the
-- request's user_id, and the party's created_by). A BEFORE INSERT trigger on wallet.party_admins raises
-- SQLSTATE RVR05 'TOO_MANY_RECEIVERS'; public.party_admin_set answers {ok:false, code:'TOO_MANY_RECEIVERS'}.
-- The cap applies to every party; rows that already exist are kept, only new ones are refused.
--
-- RPCs (all SECURITY DEFINER, search_path ''):
--   host_party_request_submit(p_request jsonb) -> {ok:true, id} | {ok:false, code:'BAD_REQUEST', field}
--       raises 42501 when not signed in (or anonymous), 54000 (hint RATE_LIMITED) after 5 requests in 24 h.
--   host_party_requests_mine()                 -> {ok:true, requests:[row...]} newest first
--   host_party_requests_list(p_status text default null)
--                                              -> {ok:true, requests:[row + organizer_display_name + party_status]}
--                                               | {ok:false, code: NOT_ADMIN | BAD_REQUEST (field status)}
--   host_party_request_review(p_id uuid, p_approve boolean, p_note text default null)
--                                              -> approve {ok:true, party_id} | reject {ok:true}
--                                               | {ok:false, code: NOT_ADMIN | NOT_FOUND | ALREADY_REVIEWED
--                                                  | BAD_REQUEST (field id | approve | note)}
--   host_party_organizer_totals()             -> {ok:true, organizers:[{user_id, name, email, parties:[{party_id,
--                                                  name, status, starts_at, tickets_sold, bookings, ticket_revenue,
--                                                  token_collected, receivers:[{user_id, email, name, total,
--                                                  receipts, is_organizer}]}]}]} | {ok:false, code:'NOT_ADMIN'}
--   party_admin_set (replaced: the 202611260022 body, unchanged, plus the TOO_MANY_RECEIVERS answer)
--
-- Security: clients get SELECT only (RLS: own rows; super admins all rows, for Realtime); every write goes
-- through the functions above. Reverse with 202612140001_host_party_approval.down.sql.

begin;

-- Pre-flight: stop before changing anything if this database lacks what this builds on.
do $$
declare
    v_need text[][] := array[
        array['public', 'is_party_editor'], array['public', 'party_admin_set'],
        array['public', 'party_set_status'], array['public', 'party_save'],
        array['wallet_private', 'party_sync'], array['wallet_private', 'rate_limit'],
        array['wallet_private', 'err'], array['wallet_private', 'is_admin'],
        array['wallet_private', 'is_party_admin'], array['wallet_private', 'role_caller_problem']];
    v_tables text[] := array['public.parties', 'public.profiles', 'public.tickets', 'auth.users', 'wallet.events',
                             'wallet.party_admins', 'wallet.admin_receipts', 'wallet.catalog_prices',
                             'wallet.admin_role_log'];
    t text;
    i int;
begin
    foreach t in array v_tables loop
        if to_regclass(t) is null then
            raise exception 'Host party approval needs table %: apply the earlier parties / wallet migrations first', t;
        end if;
    end loop;
    for i in 1 .. array_length(v_need, 1) loop
        if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                        where n.nspname = v_need[i][1] and p.proname = v_need[i][2]) then
            raise exception 'Host party approval needs %.%(): apply the earlier parties / wallet migrations first',
                v_need[i][1], v_need[i][2];
        end if;
    end loop;
    if to_regclass('public.host_party_requests') is not null or to_regclass('public.host_party_admin_emails') is not null
       or exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname like 'host\_party\_%') then
        raise exception 'host_party_requests (or an older draft of it) is already installed: run 202612140001_host_party_approval.down.sql first';
    end if;
end;
$$;

-- ===========================================================================
-- Table
-- ===========================================================================

create table public.host_party_requests (
    id          uuid primary key default gen_random_uuid(),
    user_id     uuid not null references auth.users (id) on delete cascade,
    host_name   text not null,
    email       text not null,
    phone       text not null,
    party_name  text not null,
    description text not null,
    category    text not null,
    city        text not null,
    venue       text not null,
    address     text not null,
    starts_at   timestamptz not null,
    ends_at     timestamptz not null,
    image_paths text[] not null default '{}',
    tiers       jsonb not null check (jsonb_typeof(tiers) = 'array'),
    extra_info  text not null default '',
    status      text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'published')),
    review_note text,
    reviewed_by uuid references auth.users (id) on delete set null,
    reviewed_at timestamptz,
    party_id    text references public.parties (id) on delete set null,
    created_at  timestamptz not null default now(),
    updated_at  timestamptz not null default now(),
    constraint host_party_requests_ends_after_starts check (ends_at > starts_at),
    constraint host_party_requests_images check (cardinality(image_paths) <= 6)
);
create index host_party_requests_user_idx on public.host_party_requests (user_id, created_at desc);
create index host_party_requests_status_idx on public.host_party_requests (status, created_at desc);
create unique index host_party_requests_party_idx on public.host_party_requests (party_id) where party_id is not null;
comment on table public.host_party_requests is
    'PARTY OPS - Requests from organizers to host a party. A super admin approves one into a draft party, then publishes it.';

alter table public.host_party_requests enable row level security;
revoke all on public.host_party_requests from public, anon, authenticated;
grant select on public.host_party_requests to authenticated;

-- Read only (Realtime): organizers see their own requests, super admins see all of them.
create policy host_party_requests_read on public.host_party_requests for select to authenticated
    using (user_id = (select auth.uid()) or (select public.is_party_editor()));

-- 5 requests per person per 24 hours.
create trigger rate_limit before insert on public.host_party_requests
    for each row execute function wallet_private.rate_limit('user_id', 'created_at', '5', '86400');

-- ===========================================================================
-- Helpers
-- ===========================================================================

-- The caller, signed in and not anonymous. Raises 42501 otherwise.
create function wallet_private.host_party_actor() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := auth.uid();
begin
    if v_me is null or coalesce((select u.is_anonymous from auth.users u where u.id = v_me), true) then
        raise exception 'Sign in again.' using errcode = '42501';
    end if;
    return v_me;
end;
$$;

-- p->>k trimmed, when it is a JSON string of lo..hi characters (after trimming); else null.
create function wallet_private.host_party_text(p jsonb, k text, lo int, hi int) returns text
language sql immutable security definer set search_path = '' as $$
    select case when jsonb_typeof(p->k) = 'string' and char_length(btrim(p->>k)) between lo and hi
                then btrim(p->>k) end;
$$;

-- A JSON number that is a whole number within lo..hi, as int; else null.
create function wallet_private.host_party_int(v jsonb, lo int, hi int) returns int
language plpgsql immutable security definer set search_path = '' as $$
declare
    n numeric;
begin
    if v is null or jsonb_typeof(v) is distinct from 'number' then
        return null;
    end if;
    n := (v #>> '{}')::numeric;
    if n <> trunc(n) or n < lo or n > hi then
        return null;
    end if;
    return n::int;
end;
$$;

create function wallet_private.host_party_bad(p_field text) returns jsonb
language sql immutable security definer set search_path = '' as $$
    select jsonb_build_object('ok', false, 'code', 'BAD_REQUEST', 'field', p_field);
$$;

-- ===========================================================================
-- Organizer RPCs
-- ===========================================================================

create function public.host_party_request_submit(p_request jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me      uuid := wallet_private.host_party_actor();
    v_host    text;
    v_email   text;
    v_phone   text;
    v_name    text;
    v_desc    text;
    v_cat     text;
    v_city    text;
    v_venue   text;
    v_address text;
    v_extra   text := '';
    v_start   timestamptz;
    v_end     timestamptz;
    v_images  text[] := '{}';
    v_tiers   jsonb := '[]'::jsonb;
    v_tname   text;
    v_price   int;
    v_qty     int;
    v_path    text;
    x         jsonb;
    v_id      uuid;
begin
    if p_request is null or jsonb_typeof(p_request) is distinct from 'object' then
        return wallet_private.host_party_bad('request');
    end if;

    v_host := wallet_private.host_party_text(p_request, 'host_name', 2, 80);
    if v_host is null then return wallet_private.host_party_bad('host_name'); end if;
    v_email := wallet_private.host_party_text(p_request, 'email', 3, 254);
    if v_email is null or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+$' then
        return wallet_private.host_party_bad('email');
    end if;
    v_phone := wallet_private.host_party_text(p_request, 'phone', 6, 20);
    if v_phone is null or v_phone !~ '^[0-9+ -]{6,20}$' then return wallet_private.host_party_bad('phone'); end if;
    v_name := wallet_private.host_party_text(p_request, 'party_name', 2, 80);
    if v_name is null then return wallet_private.host_party_bad('party_name'); end if;
    v_desc := wallet_private.host_party_text(p_request, 'description', 1, 2000);
    if v_desc is null then return wallet_private.host_party_bad('description'); end if;
    v_cat := wallet_private.host_party_text(p_request, 'category', 1, 40);
    if v_cat is null then return wallet_private.host_party_bad('category'); end if;
    v_city := wallet_private.host_party_text(p_request, 'city', 2, 60);
    if v_city is null then return wallet_private.host_party_bad('city'); end if;
    v_venue := wallet_private.host_party_text(p_request, 'venue', 2, 120);
    if v_venue is null then return wallet_private.host_party_bad('venue'); end if;
    v_address := wallet_private.host_party_text(p_request, 'address', 2, 300);
    if v_address is null then return wallet_private.host_party_bad('address'); end if;

    if jsonb_typeof(p_request->'starts_at') is distinct from 'string' then
        return wallet_private.host_party_bad('starts_at');
    end if;
    begin
        v_start := (p_request->>'starts_at')::timestamptz;
    exception when others then
        return wallet_private.host_party_bad('starts_at');
    end;
    if v_start is null or not isfinite(v_start) or v_start <= now() then
        return wallet_private.host_party_bad('starts_at');
    end if;
    if jsonb_typeof(p_request->'ends_at') is distinct from 'string' then
        return wallet_private.host_party_bad('ends_at');
    end if;
    begin
        v_end := (p_request->>'ends_at')::timestamptz;
    exception when others then
        return wallet_private.host_party_bad('ends_at');
    end;
    if v_end is null or not isfinite(v_end) or v_end <= v_start or v_end > v_start + interval '24 hours' then
        return wallet_private.host_party_bad('ends_at');
    end if;

    -- Photos: 0-6 Storage paths inside the caller's own folder of the host-party-requests bucket.
    if coalesce(jsonb_typeof(p_request->'image_paths'), 'null') <> 'null' then
        if jsonb_typeof(p_request->'image_paths') <> 'array' or jsonb_array_length(p_request->'image_paths') > 6 then
            return wallet_private.host_party_bad('image_paths');
        end if;
        for x in select value from jsonb_array_elements(p_request->'image_paths') loop
            v_path := x #>> '{}';
            if jsonb_typeof(x) <> 'string' or char_length(v_path) > 300
               or left(v_path, char_length(v_me::text) + 1) <> v_me::text || '/'
               or char_length(v_path) <= char_length(v_me::text) + 1
               or v_path !~ '^[A-Za-z0-9._/-]+$' or position('..' in v_path) > 0 or position('//' in v_path) > 0 then
                return wallet_private.host_party_bad('image_paths');
            end if;
            v_images := v_images || v_path;
        end loop;
    end if;

    -- Ticket tiers: 1-6 of {name 1-40, price 0-200000 rupees, quantity 1-10000}.
    if jsonb_typeof(p_request->'tiers') is distinct from 'array'
       or jsonb_array_length(p_request->'tiers') not between 1 and 6 then
        return wallet_private.host_party_bad('tiers');
    end if;
    for x in select value from jsonb_array_elements(p_request->'tiers') loop
        if jsonb_typeof(x) <> 'object' then return wallet_private.host_party_bad('tiers'); end if;
        v_tname := wallet_private.host_party_text(x, 'name', 1, 40);
        v_price := wallet_private.host_party_int(x->'price', 0, 200000);
        v_qty := wallet_private.host_party_int(x->'quantity', 1, 10000);
        if v_tname is null or v_price is null or v_qty is null then
            return wallet_private.host_party_bad('tiers');
        end if;
        v_tiers := v_tiers || jsonb_build_array(jsonb_build_object('name', v_tname, 'price', v_price, 'quantity', v_qty));
    end loop;

    if coalesce(jsonb_typeof(p_request->'extra_info'), 'null') <> 'null' then
        v_extra := wallet_private.host_party_text(p_request, 'extra_info', 0, 1000);
        if v_extra is null then return wallet_private.host_party_bad('extra_info'); end if;
    end if;

    insert into public.host_party_requests (user_id, host_name, email, phone, party_name, description, category, city,
                                            venue, address, starts_at, ends_at, image_paths, tiers, extra_info)
    values (v_me, v_host, v_email, v_phone, v_name, v_desc, v_cat, v_city, v_venue, v_address, v_start, v_end,
            v_images, v_tiers, v_extra)
    returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;

create function public.host_party_requests_mine() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_me uuid := wallet_private.host_party_actor();
begin
    return jsonb_build_object('ok', true, 'requests', coalesce((
        select jsonb_agg(to_jsonb(r) order by r.created_at desc, r.id)
          from public.host_party_requests r
         where r.user_id = v_me), '[]'::jsonb));
end;
$$;

-- ===========================================================================
-- Super admin RPCs
-- ===========================================================================

create function public.host_party_requests_list(p_status text default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
    if not coalesce(public.is_party_editor(), false) then
        return wallet_private.err('NOT_ADMIN');
    end if;
    if p_status is not null and p_status not in ('pending', 'approved', 'rejected', 'published') then
        return wallet_private.host_party_bad('status');
    end if;
    return jsonb_build_object('ok', true, 'requests', coalesce((
        select jsonb_agg(to_jsonb(r) || jsonb_build_object(
                   'organizer_display_name', nullif(btrim(pr.display_name), ''),
                   'party_status', pt.status)
                 order by r.created_at desc, r.id)
          from public.host_party_requests r
          left join public.profiles pr on pr.id = r.user_id
          left join public.parties pt on pt.id = r.party_id
         where p_status is null or r.status = p_status), '[]'::jsonb));
end;
$$;

create function public.host_party_request_review(p_id uuid, p_approve boolean, p_note text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_admin  uuid := auth.uid();
    v_note   text := nullif(btrim(coalesce(p_note, '')), '');
    r        public.host_party_requests%rowtype;
    v_slug   text;
    v_pid    text;
    v_passes jsonb;
    v_try    int := 0;
begin
    if not coalesce(public.is_party_editor(), false) then
        return wallet_private.err('NOT_ADMIN');
    end if;
    if p_id is null then return wallet_private.host_party_bad('id'); end if;
    if p_approve is null then return wallet_private.host_party_bad('approve'); end if;
    if char_length(v_note) > 1000 then return wallet_private.host_party_bad('note'); end if;

    select * into r from public.host_party_requests q where q.id = p_id for update;
    if not found then
        return wallet_private.err('NOT_FOUND');
    end if;
    if r.status <> 'pending' then
        return wallet_private.err('ALREADY_REVIEWED');
    end if;

    if not p_approve then
        update public.host_party_requests q
           set status = 'rejected', review_note = v_note, reviewed_by = v_admin, reviewed_at = now(), updated_at = now()
         where q.id = p_id;
        return jsonb_build_object('ok', true);
    end if;

    -- Party id: slug of the name + '-' + 6 random hex characters (^[a-z0-9-]{3,64}$), free in parties and
    -- in wallet.events (party_save refuses an id that is already an event_ref).
    v_slug := btrim(regexp_replace(lower(r.party_name), '[^a-z0-9]+', '-', 'g'), '-');
    v_slug := btrim(left(v_slug, 57), '-');
    if v_slug = '' then
        v_slug := 'party';
    end if;
    loop
        v_pid := v_slug || '-' || substr(md5(gen_random_uuid()::text), 1, 6);
        exit when not exists (select 1 from public.parties pt where pt.id = v_pid)
              and not exists (select 1 from wallet.events e where e.event_ref = v_pid);
        v_try := v_try + 1;
        if v_try >= 20 then
            raise exception 'host_party_request_review: no free party id for %', v_slug;
        end if;
    end loop;
    if v_pid !~ '^[a-z0-9-]{3,64}$' then
        raise exception 'host_party_request_review: bad party id %', v_pid;
    end if;

    select jsonb_agg(jsonb_build_object('id', 't' || t.n, 'name', t.v->>'name', 'price', (t.v->>'price')::int,
                                        'capacity', (t.v->>'quantity')::int, 'perks', '[]'::jsonb,
                                        'zone_id', null) order by t.n)
      into v_passes
      from jsonb_array_elements(r.tiers) with ordinality as t(v, n);

    -- A DRAFT: hidden from the app, no wallet.events row, no tickets until a super admin publishes it.
    insert into public.parties (id, name, venue, city, address, starts_at, ends_at, genres, about, about_title,
                                poster_path, lineup, passes, venue_plan, status, created_by, updated_by)
    values (v_pid, r.party_name, r.venue, r.city, r.address, r.starts_at, r.ends_at, array[r.category],
            r.description, null, null, '[]'::jsonb, coalesce(v_passes, '[]'::jsonb), null, 'draft', r.user_id, v_admin);

    update public.host_party_requests q
       set status = 'approved', party_id = v_pid, review_note = v_note, reviewed_by = v_admin, reviewed_at = now(),
           updated_at = now()
     where q.id = p_id;
    return jsonb_build_object('ok', true, 'party_id', v_pid);
end;
$$;

-- Per organizer (request user_id): their parties that were published from a request, with ticket sales
-- (paid, not cancelled/refunded), Rave Tokens taken by the team (wallet.admin_receipts, as
-- organizer_overview counts them) and each receiver's share.
create function public.host_party_organizer_totals() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
    v_out jsonb;
begin
    if not coalesce(public.is_party_editor(), false) then
        return wallet_private.err('NOT_ADMIN');
    end if;

    with pt as (
        select q.user_id as organizer, p.id, p.name, p.status, p.starts_at, e.eid
          from public.host_party_requests q
          join public.parties p on p.id = q.party_id
          left join wallet.events e on e.event_ref = p.id
         where q.status = 'published'
    ), tk as (
        select t.event_id, coalesce(sum(t.quantity), 0)::int as sold, count(*)::int as bookings,
               coalesce(sum(t.total), 0)::bigint as revenue
          from public.tickets t
         where t.event_id in (select id from pt) and t.payment_status = 'paid' and t.status <> 'Cancelled'
         group by 1
    ), rc as (
        select r.eid, r.admin_user, sum(r.amount)::bigint as total, count(*)::int as receipts
          from wallet.admin_receipts r
         where r.eid in (select eid from pt where eid is not null)
         group by 1, 2
    ), mem as (
        select pa.eid, pa.user_id from wallet.party_admins pa where pa.eid in (select eid from pt where eid is not null)
        union
        select rc.eid, rc.admin_user from rc
    ), recv as (
        select m.eid,
               jsonb_agg(jsonb_build_object(
                   'user_id', m.user_id, 'email', u.email, 'name', nullif(btrim(pr.display_name), ''),
                   'total', coalesce(rc.total, 0), 'receipts', coalesce(rc.receipts, 0),
                   'is_organizer', exists (select 1 from pt where pt.eid = m.eid and pt.organizer = m.user_id))
                   order by coalesce(rc.total, 0) desc, u.email, m.user_id) as receivers
          from mem m
          left join rc on rc.eid = m.eid and rc.admin_user = m.user_id
          left join auth.users u on u.id = m.user_id
          left join public.profiles pr on pr.id = m.user_id
         group by m.eid
    ), tot as (
        select rc.eid, sum(rc.total)::bigint as total from rc group by 1
    ), per_org as (
        select pt.organizer,
               jsonb_agg(jsonb_build_object(
                   'party_id', pt.id, 'name', pt.name, 'status', pt.status, 'starts_at', pt.starts_at,
                   'tickets_sold', coalesce(tk.sold, 0), 'bookings', coalesce(tk.bookings, 0),
                   'ticket_revenue', coalesce(tk.revenue, 0), 'token_collected', coalesce(tot.total, 0),
                   'receivers', coalesce(recv.receivers, '[]'::jsonb))
                   order by pt.starts_at, pt.id) as parties
          from pt
          left join tk on tk.event_id = pt.id
          left join tot on tot.eid = pt.eid
          left join recv on recv.eid = pt.eid
         group by pt.organizer
    )
    select jsonb_agg(jsonb_build_object(
               'user_id', o.organizer,
               'name', nullif(btrim(pr.display_name), ''),
               'email', coalesce(u.email, (select q.email from public.host_party_requests q
                                            where q.user_id = o.organizer order by q.created_at desc limit 1)),
               'parties', o.parties)
               order by lower(coalesce(nullif(btrim(pr.display_name), ''), u.email, '')), o.organizer)
      into v_out
      from per_org o
      left join auth.users u on u.id = o.organizer
      left join public.profiles pr on pr.id = o.organizer;

    return jsonb_build_object('ok', true, 'organizers', coalesce(v_out, '[]'::jsonb));
end;
$$;

-- ===========================================================================
-- Publishing hook: request -> published, wallet event, organizer on the team
-- ===========================================================================

create function wallet_private.host_party_published() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
    r     record;
    v_eid int;
begin
    select q.id, q.user_id, q.status, q.reviewed_by into r
      from public.host_party_requests q where q.party_id = new.id for update;
    if not found then
        return null;
    end if;
    if r.status <> 'published' then
        update public.host_party_requests q set status = 'published', updated_at = now() where q.id = r.id;
    end if;

    -- party_set_status calls party_sync right after this UPDATE; on a first publish the events row does not
    -- exist yet, so make it here (party_sync upserts: the second call changes nothing).
    select e.eid into v_eid from wallet.events e where e.event_ref = new.id;
    if v_eid is null then
        perform wallet_private.party_sync(new.id);
        select e.eid into strict v_eid from wallet.events e where e.event_ref = new.id;
    end if;

    insert into wallet.party_admins (eid, user_id, added_by)
    values (v_eid, r.user_id, coalesce(auth.uid(), r.reviewed_by))
    on conflict (eid, user_id) do nothing;
    if found then
        insert into wallet.admin_role_log (actor, target, action)
        values (coalesce(auth.uid(), r.reviewed_by, r.user_id), r.user_id, 'party_add');
    end if;
    return null;
end;
$$;

create trigger host_party_published
    after update of status on public.parties
    for each row
    when (new.status = 'published' and old.status is distinct from 'published')
    execute function wallet_private.host_party_published();

-- ===========================================================================
-- Receivers cap: 4 team admins per party besides its organizer
-- ===========================================================================

create function wallet_private.party_admins_cap() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
    v_ref   text;
    v_count int;
begin
    -- One add at a time per party, so two adds can't both take the last place.
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('party_admins:' || new.eid, 0));
    -- Already on the team: let the insert's ON CONFLICT DO NOTHING answer it.
    if exists (select 1 from wallet.party_admins pa where pa.eid = new.eid and pa.user_id = new.user_id) then
        return new;
    end if;
    select e.event_ref into v_ref from wallet.events e where e.eid = new.eid;
    -- The organizer never counts: the request's user and the party's creator.
    if exists (select 1 from public.host_party_requests q where q.party_id = v_ref and q.user_id = new.user_id)
       or exists (select 1 from public.parties p where p.id = v_ref and p.created_by = new.user_id) then
        return new;
    end if;
    select count(*) into v_count
      from wallet.party_admins pa
     where pa.eid = new.eid
       and not exists (select 1 from public.host_party_requests q where q.party_id = v_ref and q.user_id = pa.user_id)
       and not exists (select 1 from public.parties p where p.id = v_ref and p.created_by = pa.user_id);
    if v_count >= 4 then
        raise exception using errcode = 'RVR05', message = 'TOO_MANY_RECEIVERS',
              detail = wallet_private.err('TOO_MANY_RECEIVERS')::text, hint = 'TOO_MANY_RECEIVERS';
    end if;
    return new;
end;
$$;

create trigger party_admins_cap
    before insert on wallet.party_admins
    for each row execute function wallet_private.party_admins_cap();

-- party_admin_set: the live body (202611260022) unchanged, except that the cap is answered as
-- {ok:false, code:'TOO_MANY_RECEIVERS'} instead of an error.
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
        begin
            insert into wallet.party_admins (eid, user_id, added_by) values (p_eid, v_target, v_actor)
            on conflict (eid, user_id) do nothing;
            v_changed := found;
        exception when sqlstate 'RVR05' then
            return wallet_private.err('TOO_MANY_RECEIVERS');
        end;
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

-- ===========================================================================
-- Storage: host-party-requests (private; skipped where Supabase Storage is absent)
-- ===========================================================================

do $$
begin
    if to_regclass('storage.buckets') is null or to_regclass('storage.objects') is null then
        raise notice 'no storage schema: host-party-requests bucket not created';
        return;
    end if;
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('host-party-requests', 'host-party-requests', false, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
    on conflict (id) do update
        set public = excluded.public, file_size_limit = excluded.file_size_limit,
            allowed_mime_types = excluded.allowed_mime_types;

    -- Organizers manage files in their own folder ('<user id>/...'); super admins can read every file.
    drop policy if exists host_party_requests_select on storage.objects;
    drop policy if exists host_party_requests_insert on storage.objects;
    drop policy if exists host_party_requests_update on storage.objects;
    drop policy if exists host_party_requests_delete on storage.objects;
    create policy host_party_requests_select on storage.objects for select to authenticated
        using (bucket_id = 'host-party-requests'
               and ((storage.foldername(name))[1] = (select auth.uid())::text or public.is_party_editor()));
    create policy host_party_requests_insert on storage.objects for insert to authenticated
        with check (bucket_id = 'host-party-requests' and (storage.foldername(name))[1] = (select auth.uid())::text);
    create policy host_party_requests_update on storage.objects for update to authenticated
        using (bucket_id = 'host-party-requests' and (storage.foldername(name))[1] = (select auth.uid())::text)
        with check (bucket_id = 'host-party-requests' and (storage.foldername(name))[1] = (select auth.uid())::text);
    create policy host_party_requests_delete on storage.objects for delete to authenticated
        using (bucket_id = 'host-party-requests' and (storage.foldername(name))[1] = (select auth.uid())::text);
end;
$$;

-- ===========================================================================
-- Grants
-- ===========================================================================

revoke all on function wallet_private.host_party_actor(), wallet_private.host_party_text(jsonb, text, int, int),
    wallet_private.host_party_int(jsonb, int, int), wallet_private.host_party_bad(text),
    wallet_private.host_party_published(), wallet_private.party_admins_cap()
    from public, anon, authenticated;

revoke all on function public.host_party_request_submit(jsonb), public.host_party_requests_mine(),
    public.host_party_requests_list(text), public.host_party_request_review(uuid, boolean, text),
    public.host_party_organizer_totals()
    from public, anon;
grant execute on function public.host_party_request_submit(jsonb), public.host_party_requests_mine(),
    public.host_party_requests_list(text), public.host_party_request_review(uuid, boolean, text),
    public.host_party_organizer_totals()
    to authenticated;
-- party_admin_set keeps its grants (create or replace).

-- ===========================================================================
-- Realtime (RLS above decides who receives each change)
-- ===========================================================================

do $$
begin
    if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
        alter publication supabase_realtime add table public.host_party_requests;
    end if;
end;
$$;

commit;
