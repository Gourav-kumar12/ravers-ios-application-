// Host party approval + four city parties migration tests: isolated PGlite, never connects to the live project.
// Run: PGLITE_MODULE=/path/to/@electric-sql/pglite/dist/index.js node supabase/tests/host_party.test.mjs
// The live pieces these migrations build on are stubbed with the live columns; party_sync,
// party_ticket_problem, party_set_status (202611260018) and party_admin_set (202611260022) are the live
// bodies. party_problem is a short stand-in that keeps the checks these tests touch (prices, address).
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
const { PGlite } = await import(pathToFileURL(process.env.PGLITE_MODULE).href);
const db = new PGlite();

const org = '11111111-1111-4111-8111-111111111111';     // organizer
const other = '22222222-2222-4222-8222-222222222222';   // another raver
const admin = '33333333-3333-4333-8333-333333333333';   // super admin
const spammer = '44444444-4444-4444-8444-444444444444';
const ghost = '55555555-5555-4555-8555-555555555555';   // anonymous sign-in
const recv = ['a1', 'a2', 'a3', 'a4', 'a5', 'a6'].map((s, i) => `6666666${i}-6666-4666-8666-66666666666${i}`);
let checks = 0;

function ok(label) { checks++; console.log(`  ok ${label}`); }
function equal(actual, expected, label) { assert.deepEqual(actual, expected); ok(label); }
async function rejects(sql, params, label, code = '42501') {
    await assert.rejects(() => db.query(sql, params), e => !code || e.code === code);
    ok(label);
}
async function login(id) {
    await db.exec('reset role; set role authenticated');
    await db.query("select set_config('request.jwt.claim.sub',$1,false)", [id ?? '']);
}
async function asSuper() {
    await db.exec('reset role');
    await db.query("select set_config('request.jwt.claim.sub','',false)");
}
async function rpc(sql, params = []) {
    const r = await db.query(sql, params);
    return Object.values(r.rows[0])[0];
}
async function one(sql, params = []) {
    return (await db.query(sql, params)).rows[0];
}
const hours = h => new Date(Date.now() + h * 3600e3).toISOString();
const req = (over = {}) => ({
    host_name: 'Olivia Rao', email: 'olivia@example.com', phone: '+91 98765-43210',
    party_name: 'Sunset Sessions!', description: 'Deep house on the roof.', category: 'House', city: 'Mumbai',
    venue: 'Rooftop 9', address: '9 Marine Drive, Mumbai', starts_at: hours(72), ends_at: hours(78),
    image_paths: [`${org}/a.jpg`, `${org}/req-1/b.png`],
    tiers: [{ name: 'Early', price: 500, quantity: 100 }, { name: 'VIP', price: 2000, quantity: 20 }],
    extra_info: 'Need a sound check at 5.', ...over,
});
const submit = p => rpc('select public.host_party_request_submit($1::jsonb)', [JSON.stringify(p)]);
const migration = name => readFile(new URL(`../migrations/${name}`, import.meta.url), 'utf8');

try {
    await db.exec(`
        create role anon; create role authenticated; create role service_role bypassrls;
        create schema auth;
        create table auth.users(id uuid primary key, email text, is_anonymous boolean not null default false,
            email_confirmed_at timestamptz default now());
        create function auth.uid() returns uuid language sql stable as
            $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
        grant usage on schema auth, public to authenticated, anon;

        create table public.profiles(id uuid primary key references auth.users(id), display_name text not null default '');

        create table public.parties (
            id text primary key check (id ~ '^[a-z0-9-]{3,64}$'), name text not null, venue text not null,
            city text not null, address text, starts_at timestamptz not null, ends_at timestamptz not null,
            genres text[] not null default '{}', about text, about_title text, poster_path text,
            lineup jsonb not null default '[]'::jsonb, passes jsonb not null default '[]'::jsonb, venue_plan jsonb,
            status text not null default 'draft' check (status in ('draft', 'published', 'cancelled')),
            created_by uuid, updated_by uuid, created_at timestamptz not null default now(),
            updated_at timestamptz not null default now(), constraint parties_ends_after_starts check (ends_at > starts_at));
        alter table public.parties enable row level security;
        grant select on public.parties to anon, authenticated;

        create table public.tickets(id uuid primary key default gen_random_uuid(), user_id uuid, event_id text not null,
            tier jsonb, quantity int not null default 1, total bigint, payment_status text not null default 'pending',
            status text not null default 'Pending', booked_at timestamptz not null default now(), used_by uuid);

        create schema wallet; create schema wallet_private;
        create table wallet.admins(user_id uuid primary key);
        create table wallet.events(eid int generated always as identity primary key, event_ref text not null unique,
            name text not null, starts_at timestamptz not null, ends_at timestamptz not null,
            status text not null default 'open' check (status in ('open', 'closed')), closed_at timestamptz,
            deleted_at timestamptz);
        create table wallet.catalog_prices(kind text not null, ref text not null, price bigint not null check (price > 0),
            primary key (kind, ref));
        create table wallet.party_admins(eid int not null references wallet.events(eid) on delete cascade,
            user_id uuid not null references auth.users(id) on delete cascade, added_by uuid,
            added_at timestamptz not null default now(), primary key (eid, user_id));
        create table wallet.admin_receipts(id uuid primary key default gen_random_uuid(), admin_user uuid not null,
            eid int references wallet.events(eid), amount bigint not null check (amount > 0),
            accepted_at timestamptz not null default now());
        create table wallet.admin_role_log(id bigint generated always as identity primary key, actor uuid not null,
            target uuid not null, action text not null check (action in ('grant', 'revoke', 'party_add', 'party_remove',
            'pass_give', 'pass_revoke')), created_at timestamptz not null default now());
        create table wallet.vendors(id uuid primary key default gen_random_uuid(), eid int not null references wallet.events(eid));

        create function wallet_private.err(p_code text) returns jsonb language sql immutable security definer
            set search_path = '' as $$ select jsonb_build_object('ok', false, 'code', p_code) $$;
        create function wallet_private.is_admin(p_user uuid) returns boolean language sql stable security definer
            set search_path = '' as $$ select p_user is not null and exists (select 1 from wallet.admins a where a.user_id = p_user) $$;
        create function wallet_private.is_party_admin(p_user uuid, p_eid int) returns boolean language sql stable
            security definer set search_path = '' as $$
            select p_user is not null and p_eid is not null
                   and (wallet_private.is_admin(p_user)
                        or exists (select 1 from wallet.party_admins pa where pa.eid = p_eid and pa.user_id = p_user)) $$;
        create function wallet_private.role_caller_problem(p_user uuid) returns text language sql stable security definer
            set search_path = '' as $$
            select case when p_user is null
                          or coalesce((select u.is_anonymous from auth.users u where u.id = p_user), true) then 'NOT_ADMIN' end $$;
        create function wallet_private.party_actor() returns uuid language sql stable security definer set search_path = '' as $$
            select u.id from auth.users u where u.id = auth.uid() and not coalesce(u.is_anonymous, false) $$;
        create function wallet_private.can_edit_party(p_user uuid, p_id text) returns boolean language sql stable
            security definer set search_path = '' as $$
            select p_user is not null and p_id is not null
                   and (wallet_private.is_admin(p_user)
                        or exists (select 1 from wallet.party_admins pa join wallet.events e on e.eid = pa.eid
                                    where pa.user_id = p_user and e.event_ref = p_id)) $$;
        create function public.can_edit_party(p_id text) returns boolean language sql stable security definer
            set search_path = '' as $$ select coalesce(wallet_private.can_edit_party(auth.uid(), p_id), false) $$;
        create function public.is_party_editor() returns boolean language sql stable security definer
            set search_path = '' as $$ select coalesce(wallet_private.is_admin(auth.uid()), false) $$;
        create policy parties_select_anon on public.parties for select to anon
            using (status in ('published', 'cancelled'));
        create policy parties_select_authenticated on public.parties for select to authenticated
            using (status in ('published', 'cancelled') or public.can_edit_party(id));

        -- Short stand-in for the live party_problem: the checks these tests rely on.
        create function wallet_private.party_problem(p jsonb) returns jsonb language plpgsql stable security definer
            set search_path = '' as $$
        declare x jsonb; i int;
        begin
            if (p->>'id') !~ '^[a-z0-9-]{3,64}$' then return wallet_private.err('BAD_REQUEST') || '{"field":"id"}'; end if;
            if char_length(coalesce(p->>'address', '')) > 200 then return wallet_private.err('BAD_REQUEST') || '{"field":"address"}'; end if;
            if jsonb_array_length(p->'passes') not between 1 and 20 then return wallet_private.err('BAD_REQUEST') || '{"field":"passes"}'; end if;
            for i in 0 .. jsonb_array_length(p->'passes') - 1 loop
                x := p->'passes'->i;
                if (x->>'id') !~ '^[a-z0-9-]{1,32}$' then
                    return wallet_private.err('BAD_REQUEST') || jsonb_build_object('field', 'passes.id', 'index', i); end if;
                if (x->>'price')::numeric not between 1 and 1000000 then
                    return wallet_private.err('BAD_REQUEST') || jsonb_build_object('field', 'passes.price', 'index', i); end if;
                if (x->>'capacity')::numeric not between 1 and 100000 then
                    return wallet_private.err('BAD_REQUEST') || jsonb_build_object('field', 'passes.capacity', 'index', i); end if;
            end loop;
            return null;
        end $$;
        create function wallet_private.party_sold_problem(p_id text, p_old jsonb, p_new jsonb) returns jsonb
            language sql stable security definer set search_path = '' as $$ select null::jsonb $$;
        create function public.party_save(p jsonb) returns jsonb language sql security definer set search_path = ''
            as $$ select wallet_private.err('NOT_ADMIN') $$;

        -- Live body (202611210010).
        create function wallet_private.party_sync(p_id text) returns void language plpgsql security definer
            set search_path = '' as $$
        declare r record;
        begin
            select p.id, p.name, p.starts_at, p.ends_at, p.passes into strict r from public.parties p where p.id = p_id;
            insert into wallet.events (event_ref, name, starts_at, ends_at)
            values (r.id, r.name, r.starts_at, r.ends_at)
            on conflict (event_ref) do update
                set name = excluded.name, starts_at = excluded.starts_at, ends_at = excluded.ends_at
              where wallet.events.status = 'open';
            insert into wallet.catalog_prices (kind, ref, price)
            select 'pass', r.id || ':' || (x->>'id'), (x->>'price')::bigint
              from jsonb_array_elements(r.passes) x
            on conflict (kind, ref) do update set price = excluded.price;
        end $$;

        -- Live body (202611210011): the booking gate.
        create function wallet_private.party_ticket_problem(p_party text, p_pass text, p_qty int, p_ticket uuid)
        returns text language plpgsql security definer set search_path = '' as $$
        declare r record; v_cap int; v_held int;
        begin
            select pt.status, pt.passes into r from public.parties pt where pt.id = p_party for update;
            if not found then return null; end if;
            if r.status <> 'published'
               or not exists (select 1 from wallet.events e where e.event_ref = p_party and e.status = 'open') then
                return 'PARTY_UNAVAILABLE';
            end if;
            select (x->>'capacity')::int into v_cap from jsonb_array_elements(r.passes) x where x->>'id' = p_pass;
            if v_cap is null then return 'PARTY_UNAVAILABLE'; end if;
            select coalesce(sum(t.quantity), 0)::int into v_held from public.tickets t
             where t.event_id = p_party and t.tier->>'id' = p_pass and t.id is distinct from p_ticket
               and (t.payment_status = 'paid' or (t.payment_status = 'pending' and t.status <> 'Cancelled'
                    and t.booked_at > now() - interval '30 minutes'));
            if v_held + coalesce(p_qty, 0) > v_cap then return 'SOLD_OUT'; end if;
            return null;
        end $$;

        -- Live body (202611260018), cancel branch unused here.
        create function public.party_set_status(p_id text, p_status text) returns jsonb language plpgsql
            security definer set search_path = '' as $$
        declare v_actor uuid := wallet_private.party_actor(); r public.parties%rowtype; v_problem jsonb; v_eid int;
        begin
            if v_actor is null then return wallet_private.err('NOT_ADMIN'); end if;
            if p_id is null or p_status is null or p_status not in ('draft', 'published', 'cancelled') then
                return wallet_private.err('BAD_REQUEST'); end if;
            if p_status = 'cancelled' and not wallet_private.is_admin(v_actor) then return wallet_private.err('NOT_ADMIN'); end if;
            if not wallet_private.can_edit_party(v_actor, p_id) then return wallet_private.err('NOT_ADMIN'); end if;
            select * into r from public.parties pt where pt.id = p_id for update;
            if not found then return wallet_private.err('NOT_FOUND'); end if;
            if r.status = p_status then
                return jsonb_build_object('ok', true, 'id', p_id, 'status', p_status, 'changed', false); end if;
            if r.status = 'cancelled' then return wallet_private.err('BAD_REQUEST'); end if;
            if p_status = 'published' then
                v_problem := coalesce(wallet_private.party_problem(to_jsonb(r)),
                                      wallet_private.party_sold_problem(p_id, r.passes, r.passes));
                if v_problem is not null then return v_problem; end if;
                update public.parties pt set status = 'published', updated_by = v_actor, updated_at = now() where pt.id = p_id;
                perform wallet_private.party_sync(p_id);
            elsif p_status = 'draft' then
                update public.parties pt set status = 'draft', updated_by = v_actor, updated_at = now() where pt.id = p_id;
            else
                raise exception 'cancel not stubbed';
            end if;
            return jsonb_build_object('ok', true, 'id', p_id, 'status', p_status, 'changed', true);
        end $$;

        -- Live body (202611260022).
        create function public.party_admin_set(p_eid int, p_email text, p_add boolean) returns jsonb language plpgsql
            security definer set search_path = '' as $$
        declare v_actor uuid := auth.uid(); v_problem text := wallet_private.role_caller_problem(v_actor);
                v_target uuid; v_changed boolean;
        begin
            if v_problem is not null then return wallet_private.err(v_problem); end if;
            if p_eid is null or p_add is null or nullif(btrim(p_email), '') is null then return wallet_private.err('BAD_REQUEST'); end if;
            if not wallet_private.is_party_admin(v_actor, p_eid) then return wallet_private.err('NOT_ADMIN'); end if;
            if not exists (select 1 from wallet.events e where e.eid = p_eid) then return wallet_private.err('NOT_FOUND'); end if;
            select u.id into v_target from auth.users u
             where lower(u.email) = lower(btrim(p_email)) and not coalesce(u.is_anonymous, false)
             order by u.email_confirmed_at nulls last, u.id limit 1;
            if v_target is null then return wallet_private.err('NO_SUCH_USER'); end if;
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
        end $$;

        create function wallet_private.rate_limit() returns trigger
         language plpgsql security definer set search_path to '' as $function$
        declare v_who uuid; v_n integer;
        begin
            execute format('select ($1).%I', tg_argv[0]) into v_who using new;
            if v_who is null then return new; end if;
            execute format('select count(*) from %I.%I where %I = $1 and %I > now() - $2',
                           tg_table_schema, tg_table_name, tg_argv[0], tg_argv[1])
               into v_n using v_who, make_interval(secs => tg_argv[3]::int);
            if v_n >= tg_argv[2]::int then
                raise exception 'Too many requests.' using errcode = '54000', hint = 'RATE_LIMITED';
            end if;
            return new;
        end; $function$;

        -- Minimal Supabase Storage.
        create schema storage;
        create table storage.buckets(id text primary key, name text not null, public boolean not null default false,
            file_size_limit bigint, allowed_mime_types text[]);
        create table storage.objects(id uuid primary key default gen_random_uuid(), bucket_id text, name text,
            owner uuid default auth.uid());
        alter table storage.objects enable row level security;
        create function storage.foldername(name text) returns text[] language sql immutable as
            $$ select (string_to_array(name, '/'))[1:array_length(string_to_array(name, '/'), 1) - 1] $$;
        grant usage on schema storage to authenticated;
        grant select, insert, update, delete on storage.objects to authenticated;
    `);
    const users = [[org, 'org@x.com', 'Olivia'], [other, 'other@x.com', 'Omar'], [admin, 'admin@x.com', 'Ada'],
        [spammer, 'spam@x.com', 'Sam'], ...recv.map((id, i) => [id, `r${i + 1}@x.com`, `Receiver ${i + 1}`])];
    for (const [id, email, name] of users) {
        await db.query('insert into auth.users(id, email) values ($1, $2)', [id, email]);
        await db.query('insert into public.profiles(id, display_name) values ($1, $2)', [id, name]);
    }
    await db.query("insert into auth.users(id, email, is_anonymous) values ($1, null, true)", [ghost]);
    await db.query('insert into wallet.admins values ($1)', [admin]);

    // Live-like state before the migrations: old demo parties and an upcoming party nobody can buy.
    const pass = JSON.stringify([{ id: 'p1', name: 'Main Floor - Phase 1', price: 799, capacity: 42, perks: [], zone_id: null }]);
    await db.query(`insert into public.parties (id, name, venue, city, starts_at, ends_at, passes, status) values
        ('evt-void-frequency', 'VOID FREQUENCY', 'Warehouse 7', 'Bengaluru', '2026-11-28 21:00+05:30', '2026-11-29 04:00+05:30', $1, 'published'),
        ('evt-bassment-004', 'BASSMENT 004', 'The Bunker', 'Mumbai', '2026-11-29 21:00+05:30', '2026-11-30 04:00+05:30', $1, 'published'),
        ('broken-future', 'BROKEN FUTURE', 'Club', 'Delhi', now() + interval '10 days', now() + interval '10 days 6 hours', $1, 'published')`, [pass]);
    await db.exec(`
        insert into wallet.events (event_ref, name, starts_at, ends_at) values
          ('evt-void-frequency', 'VOID FREQUENCY', '2026-11-28 21:00+05:30', '2026-11-29 04:00+05:30'),
          ('evt-bassment-004', 'BASSMENT 004', '2026-11-29 21:00+05:30', '2026-11-30 04:00+05:30');
        insert into public.tickets (event_id, tier, quantity, total, payment_status, status)
        values ('evt-void-frequency', '{"id":"p1"}', 1, 799, 'paid', 'Confirmed');
    `);

    // ════════════════════════ 202612140001 host party approval ════════════════════════
    await db.exec(await migration('202612140001_host_party_approval.sql'));
    ok('host party migration applies');
    const again = await migration('202612140001_host_party_approval.sql');
    await assert.rejects(() => db.exec(again), e => /already installed/.test(e.message));
    await db.exec('rollback');
    ok('running it twice is refused with a clear message');

    equal((await one("select public, file_size_limit, allowed_mime_types from storage.buckets where id = 'host-party-requests'")),
        { public: false, file_size_limit: 5242880, allowed_mime_types: ['image/jpeg', 'image/png', 'image/webp'] },
        'private bucket, 5 MB, jpeg/png/webp');

    // ── Submit: auth and validation ─────────────────────────────────────
    await db.exec('reset role; set role anon');
    await rejects('select public.host_party_request_submit($1::jsonb)', [JSON.stringify(req())], 'anon cannot submit');
    await login(null);
    await rejects('select public.host_party_request_submit($1::jsonb)', [JSON.stringify(req())], 'no session: 42501');
    await login(ghost);
    await rejects('select public.host_party_request_submit($1::jsonb)', [JSON.stringify(req())], 'anonymous account: 42501');

    await login(org);
    const bad = async (over, field, label) => equal(await submit(req(over)), { ok: false, code: 'BAD_REQUEST', field }, label);
    await bad({ party_name: 'x' }, 'party_name', 'party_name too short');
    await bad({ party_name: 'y'.repeat(81) }, 'party_name', 'party_name too long');
    await bad({ host_name: ' ' }, 'host_name', 'host_name blank');
    await bad({ email: 'no-at-sign' }, 'email', 'email needs @');
    await bad({ phone: 'call me' }, 'phone', 'phone letters refused');
    await bad({ phone: '12345' }, 'phone', 'phone too short');
    await bad({ description: '' }, 'description', 'description required');
    await bad({ category: 'c'.repeat(41) }, 'category', 'category too long');
    await bad({ city: 'X' }, 'city', 'city too short');
    await bad({ venue: 'V' }, 'venue', 'venue too short');
    await bad({ address: 'a'.repeat(301) }, 'address', 'address too long');
    await bad({ starts_at: hours(-1), ends_at: hours(3) }, 'starts_at', 'start in the past');
    await bad({ starts_at: 'not a date' }, 'starts_at', 'start not a timestamp');
    await bad({ ends_at: hours(71) }, 'ends_at', 'end before start');
    await bad({ ends_at: hours(97) }, 'ends_at', 'end more than 24 h after start');
    await bad({ image_paths: [`${other}/x.jpg`] }, 'image_paths', "image in someone else's folder");
    await bad({ image_paths: [`${org}/../x.jpg`] }, 'image_paths', 'image path with ..');
    await bad({ image_paths: Array(7).fill(`${org}/x.jpg`) }, 'image_paths', 'more than 6 images');
    await bad({ tiers: [] }, 'tiers', 'no tiers');
    await bad({ tiers: Array(7).fill({ name: 'GA', price: 1, quantity: 1 }) }, 'tiers', 'more than 6 tiers');
    await bad({ tiers: [{ name: 'GA', price: 200001, quantity: 1 }] }, 'tiers', 'tier price over 200000');
    await bad({ tiers: [{ name: 'GA', price: 9.5, quantity: 1 }] }, 'tiers', 'tier price not whole');
    await bad({ tiers: [{ name: 'GA', price: 100, quantity: 0 }] }, 'tiers', 'tier quantity 0');
    await bad({ tiers: [{ name: '', price: 100, quantity: 1 }] }, 'tiers', 'tier name empty');
    await bad({ extra_info: 'e'.repeat(1001) }, 'extra_info', 'extra_info too long');

    // ── Submit: happy path ──────────────────────────────────────────────
    const s1 = await submit(req());
    equal([s1.ok, typeof s1.id], [true, 'string'], 'organizer submits a request');
    const row = await one('select status, tiers, image_paths, extra_info, user_id from public.host_party_requests where id = $1', [s1.id]);
    equal([row.status, row.tiers.length, row.image_paths.length, row.user_id], ['pending', 2, 2, org], 'stored as pending with tiers and photos');
    const s2 = await submit(req({ party_name: 'Second Night', image_paths: null, extra_info: null }));
    equal(s2.ok, true, 'photos and extra_info are optional');
    const sFree = await submit(req({ party_name: 'Free Night', tiers: [{ name: 'Free', price: 0, quantity: 50 }] }));
    equal(sFree.ok, true, 'a free (price 0) tier is accepted at submit');
    await rejects("insert into public.host_party_requests (user_id, host_name, email, phone, party_name, description, category, city, venue, address, starts_at, ends_at, tiers) values ($1, 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', now() + interval '1 day', now() + interval '2 days', '[]')",
        [org], 'clients cannot insert requests directly');
    await rejects("update public.host_party_requests set status = 'approved'", [], 'clients cannot update requests directly');

    // ── Reading ─────────────────────────────────────────────────────────
    equal((await db.query('select id from public.host_party_requests')).rows.length, 3, 'organizer reads own rows (Realtime)');
    equal((await rpc('select public.host_party_requests_mine()')).requests.map(r => r.party_name),
        ['Free Night', 'Second Night', 'Sunset Sessions!'], 'mine: own requests, newest first');
    await login(other);
    equal((await db.query('select id from public.host_party_requests')).rows.length, 0, "another user can't read them");
    equal((await rpc('select public.host_party_requests_mine()')).requests, [], 'mine is empty for another user');
    equal(await rpc('select public.host_party_requests_list()'), { ok: false, code: 'NOT_ADMIN' }, 'non-admin cannot list');
    equal(await rpc('select public.host_party_request_review($1, true)', [s1.id]), { ok: false, code: 'NOT_ADMIN' }, 'non-admin cannot review');
    equal(await rpc('select public.host_party_organizer_totals()'), { ok: false, code: 'NOT_ADMIN' }, 'non-admin cannot see totals');
    await login(org);
    equal(await rpc('select public.host_party_request_review($1, true)', [s1.id]), { ok: false, code: 'NOT_ADMIN' }, 'organizer cannot approve their own');

    await login(admin);
    const list = await rpc("select public.host_party_requests_list('pending')");
    equal([list.ok, list.requests.length, list.requests[2].organizer_display_name, list.requests[2].party_status],
        [true, 3, 'Olivia', null], 'admin lists pending with organizer name');
    equal((await rpc("select public.host_party_requests_list('bogus')")).field, 'status', 'unknown status filter refused');
    equal((await db.query('select id from public.host_party_requests')).rows.length, 3, 'admin reads all rows (Realtime)');

    // ── Review ──────────────────────────────────────────────────────────
    const ap = await rpc("select public.host_party_request_review($1, true, 'Looks great')", [s1.id]);
    equal(ap.ok, true, 'admin approves');
    assert.match(ap.party_id, /^sunset-sessions-[0-9a-f]{6}$/); ok(`party id is a slug + 6 hex (${ap.party_id})`);
    const party = await one('select * from public.parties where id = $1', [ap.party_id]);
    equal([party.status, party.name, party.venue, party.city, party.address, party.about, party.genres, party.poster_path, party.created_by],
        ['draft', 'Sunset Sessions!', 'Rooftop 9', 'Mumbai', '9 Marine Drive, Mumbai', 'Deep house on the roof.', ['House'], null, org],
        'approval makes a DRAFT party from the request');
    equal(party.passes, [
        { id: 't1', name: 'Early', price: 500, capacity: 100, perks: [], zone_id: null },
        { id: 't2', name: 'VIP', price: 2000, capacity: 20, perks: [], zone_id: null }], 'tiers become passes t1..tN');
    equal((await one('select status, party_id, review_note, reviewed_by from public.host_party_requests where id = $1', [s1.id])),
        { status: 'approved', party_id: ap.party_id, review_note: 'Looks great', reviewed_by: admin }, 'request approved and linked');
    await asSuper();
    equal(await rpc("select wallet_private.party_ticket_problem($1, 't1', 1, null)", [ap.party_id]), 'PARTY_UNAVAILABLE',
        'the draft cannot sell tickets');
    equal((await db.query('select 1 from wallet.events where event_ref = $1', [ap.party_id])).rows.length, 0, 'no wallet event before publishing');
    await login(other);
    equal((await db.query('select 1 from public.parties where id = $1', [ap.party_id])).rows.length, 0, 'draft hidden from other users');
    await login(org);
    equal((await db.query('select 1 from public.parties where id = $1', [ap.party_id])).rows.length, 0, 'draft hidden from the organizer too');
    await db.exec('reset role; set role anon');
    equal((await db.query('select 1 from public.parties where id = $1', [ap.party_id])).rows.length, 0, 'draft hidden from anon');

    await login(admin);
    equal(await rpc("select public.host_party_request_review($1, false, 'Venue too small')", [s2.id]), { ok: true }, 'admin rejects');
    equal((await one('select status, review_note, party_id from public.host_party_requests where id = $1', [s2.id])),
        { status: 'rejected', review_note: 'Venue too small', party_id: null }, 'rejected with note, no party');
    equal(await rpc('select public.host_party_request_review($1, true)', [s2.id]), { ok: false, code: 'ALREADY_REVIEWED' }, 'rejected cannot be approved');
    equal(await rpc('select public.host_party_request_review($1, false)', [s1.id]), { ok: false, code: 'ALREADY_REVIEWED' }, 'approved cannot be reviewed again');
    equal(await rpc('select public.host_party_request_review($1, true)', [crypto.randomUUID()]), { ok: false, code: 'NOT_FOUND' }, 'unknown request');
    await login(org);
    equal((await rpc('select public.host_party_requests_mine()')).requests.find(r => r.id === s2.id).review_note, 'Venue too small',
        'organizer sees the rejection note');

    // ── Publishing ──────────────────────────────────────────────────────
    await login(admin);
    const pub = await rpc("select public.party_set_status($1, 'published')", [ap.party_id]);
    equal([pub.ok, pub.status], [true, 'published'], 'admin publishes with party_set_status');
    equal((await one('select status from public.host_party_requests where id = $1', [s1.id])).status, 'published', 'request flips to published');
    await asSuper();
    const ev = await one('select eid, status from wallet.events where event_ref = $1', [ap.party_id]);
    equal(ev.status, 'open', 'publishing made an open wallet event');
    equal((await db.query('select 1 from wallet.events where event_ref = $1', [ap.party_id])).rows.length, 1, 'only one wallet event row');
    equal((await db.query("select ref, price from wallet.catalog_prices where ref like $1 order by ref", [`${ap.party_id}:%`])).rows,
        [{ ref: `${ap.party_id}:t1`, price: 500 }, { ref: `${ap.party_id}:t2`, price: 2000 }], 'catalog prices per tier');
    equal((await db.query('select user_id, added_by from wallet.party_admins where eid = $1', [ev.eid])).rows,
        [{ user_id: org, added_by: admin }], 'organizer added to the party team');
    equal((await one("select count(*)::int as n from wallet.admin_role_log where target = $1 and action = 'party_add'", [org])).n, 1, 'logged once');
    equal(await rpc("select wallet_private.party_ticket_problem($1, 't1', 2, null)", [ap.party_id]), null, 'published party sells tickets');
    await login(admin);
    await rpc("select public.party_set_status($1, 'draft')", [ap.party_id]);
    await rpc("select public.party_set_status($1, 'published')", [ap.party_id]);
    await asSuper();
    equal([(await one('select count(*)::int as n from wallet.party_admins where eid = $1', [ev.eid])).n,
           (await one('select count(*)::int as n from wallet.events where event_ref = $1', [ap.party_id])).n], [1, 1],
        'republishing adds nothing twice');
    await login(org);
    equal((await db.query('select 1 from public.parties where id = $1', [ap.party_id])).rows.length, 1, 'organizer sees the live party');

    // A free tier must be priced before publishing (catalog prices are > 0 and the party checks need >= 1).
    await login(admin);
    const apFree = await rpc('select public.host_party_request_review($1, true)', [sFree.id]);
    equal((await rpc("select public.party_set_status($1, 'published')", [apFree.party_id])).field, 'passes.price',
        'publishing a price-0 tier is refused until the admin edits the price');

    // ── Receivers cap ───────────────────────────────────────────────────
    for (let i = 0; i < 4; i++) {
        equal(await rpc('select public.party_admin_set($1, $2, true)', [ev.eid, `r${i + 1}@x.com`]), { ok: true }, `receiver ${i + 1} added`);
    }
    equal(await rpc('select public.party_admin_set($1, $2, true)', [ev.eid, 'r5@x.com']), { ok: false, code: 'TOO_MANY_RECEIVERS' },
        '5th receiver refused (organizer not counted)');
    equal(await rpc('select public.party_admin_set($1, $2, true)', [ev.eid, 'r1@x.com']), { ok: true }, 're-adding an existing receiver is fine');
    await asSuper();
    await assert.rejects(() => db.query('insert into wallet.party_admins (eid, user_id) values ($1, $2)', [ev.eid, recv[5]]),
        e => e.code === 'RVR05' && e.message === 'TOO_MANY_RECEIVERS');
    ok('the cap holds for direct inserts too (RVR05)');
    await login(org);
    equal(await rpc('select public.party_admin_set($1, $2, false)', [ev.eid, 'r4@x.com']), { ok: true }, 'organizer removes a receiver');
    equal(await rpc('select public.party_admin_set($1, $2, true)', [ev.eid, 'r5@x.com']), { ok: true }, 'then can add another');
    await asSuper();
    equal((await one('select count(*)::int as n from wallet.party_admins where eid = $1', [ev.eid])).n, 5, 'organizer + 4 receivers');

    // ── Totals ──────────────────────────────────────────────────────────
    await db.query(`insert into public.tickets (user_id, event_id, tier, quantity, total, payment_status, status) values
        ($1, $2, '{"id":"t1"}', 2, 1000, 'paid', 'Confirmed'),
        ($1, $2, '{"id":"t2"}', 1, 2000, 'paid', 'Used'),
        ($1, $2, '{"id":"t1"}', 1, 500, 'paid', 'Cancelled'),
        ($1, $2, '{"id":"t1"}', 3, 1500, 'pending', 'Pending')`, [other, ap.party_id]);
    await db.query(`insert into wallet.admin_receipts (admin_user, eid, amount) values ($1, $3, 300), ($1, $3, 200), ($2, $3, 100)`,
        [recv[0], org, ev.eid]);
    await login(admin);
    const totals = await rpc('select public.host_party_organizer_totals()');
    equal([totals.ok, totals.organizers.length], [true, 1], 'totals: one organizer');
    const o = totals.organizers[0];
    equal([o.user_id, o.name, o.email, o.parties.length], [org, 'Olivia', 'org@x.com', 1], 'organizer identity');
    const tp = o.parties[0];
    equal([tp.party_id, tp.name, tp.tickets_sold, tp.bookings, tp.ticket_revenue, tp.token_collected],
        [ap.party_id, 'Sunset Sessions!', 3, 2, 3000, 600], 'tickets sold, bookings, paid revenue (cancelled excluded), tokens collected');
    assert.ok(typeof tp.starts_at === 'string'); ok('starts_at present');
    equal(tp.receivers.length, 5, 'every team member is listed');
    equal(tp.receivers.slice(0, 2).map(r => [r.email, r.name, r.total, r.receipts, r.is_organizer]),
        [['r1@x.com', 'Receiver 1', 500, 2, false], ['org@x.com', 'Olivia', 100, 1, true]], 'per-receiver totals, biggest first');

    // ── Rate limit ──────────────────────────────────────────────────────
    await login(spammer);
    for (let i = 0; i < 5; i++) equal((await submit(req({ image_paths: [] }))).ok, true, `request ${i + 1} of 5`);
    await rejects('select public.host_party_request_submit($1::jsonb)', [JSON.stringify(req({ image_paths: [] }))],
        '6th request in 24 h is rate limited', '54000');

    // ── Storage policies ────────────────────────────────────────────────
    await login(org);
    await db.query("insert into storage.objects (bucket_id, name) values ('host-party-requests', $1)", [`${org}/a.jpg`]);
    ok('organizer uploads into their own folder');
    await rejects("insert into storage.objects (bucket_id, name) values ('host-party-requests', $1)", [`${other}/a.jpg`],
        "organizer cannot upload into someone else's folder");
    await login(other);
    equal((await db.query("select 1 from storage.objects where bucket_id = 'host-party-requests'")).rows.length, 0,
        "other users can't see the photos");
    await login(admin);
    equal((await db.query("select 1 from storage.objects where bucket_id = 'host-party-requests'")).rows.length, 1,
        'super admin can see every photo');

    // ════════════════════════ 202612140002 four city parties ════════════════════════
    await asSuper();
    await db.exec(await migration('202612140002_four_city_parties.sql'));
    ok('four city parties migration applies');
    const city = (await db.query(`select p.id, p.name, p.status, p.venue, p.city, p.address, p.poster_path, p.genres,
               p.about_title, p.ends_at - p.starts_at = interval '6 hours' as six_h, to_char(p.starts_at at time zone 'Asia/Kolkata', 'DD HH24:MI') as starts,
               e.status as ev, (select count(*)::int from wallet.catalog_prices c where c.ref like p.id || ':%') as prices
          from public.parties p left join wallet.events e on e.event_ref = p.id
         where p.id like '%-party-2026' order by p.starts_at`)).rows;
    equal(city.map(c => [c.id, c.status, c.ev, c.prices, c.starts, c.six_h]), [
        ['mumbai-party-2026', 'published', 'open', 3, '25 18:00', true],
        ['gurgaon-party-2026', 'published', 'open', 3, '28 18:00', true],
        ['delhi-party-2026', 'published', 'open', 3, '29 18:00', true],
        ['pune-party-2026', 'published', 'open', 3, '30 18:00', true]], 'four published parties with open wallet events and prices');
    equal(city.map(c => c.poster_path), ['bundled:party-confetti', 'bundled:party-neon-hands', 'bundled:party-fairy-lights', 'bundled:party-confetti'],
        'bundled posters');
    equal([city[1].name, city[1].venue, city[1].city, city[1].address, city[1].genres, city[1].about_title],
        ['Gurgaon Party', 'Gurgaon', 'Gurgaon', 'Venue address to be confirmed, Gurgaon', ['House'], 'SAMPLE LISTING'], 'city fields');
    equal((await one("select passes from public.parties where id = 'pune-party-2026'")).passes.map(p => [p.id, p.name, p.price, p.capacity]),
        [['p1', 'Main Floor - Phase 1', 1000, 300], ['pit', 'Front Pit', 1500, 100], ['deck', 'VIP Deck', 2000, 40]], 'three passes, ASCII names');
    equal(await rpc("select wallet_private.party_ticket_problem('mumbai-party-2026', 'deck', 2, null)"), null, 'city party tickets are buyable');
    equal(await rpc("select wallet_private.party_ticket_problem('delhi-party-2026', 'deck', 41, null)"), 'SOLD_OUT', 'capacity still enforced');
    equal((await db.query("select id, status from public.parties where id like 'evt-%' order by id")).rows,
        [{ id: 'evt-bassment-004', status: 'draft' }, { id: 'evt-void-frequency', status: 'published' }],
        'old demo party unpublished; the one with paid tickets stays published');
    equal((await one("select status from wallet.events where event_ref = 'broken-future'"))?.status, 'open', 'repair: upcoming party gets an open wallet event');
    equal(await rpc("select wallet_private.party_ticket_problem('broken-future', 'p1', 1, null)"), null, 'repair: it can sell tickets now');
    await assert.rejects(() => migration('202612140002_four_city_parties.sql').then(s => db.exec(s)), e => /already exist/.test(e.message));
    await db.exec('rollback');
    ok('running the seed twice is refused with a clear message');

    // ── Down migrations ─────────────────────────────────────────────────
    await db.exec(await migration('202612140002_four_city_parties.down.sql'));
    equal([(await one("select count(*)::int as n from public.parties where id like '%-party-2026'")).n,
           (await one("select count(*)::int as n from wallet.events where event_ref like '%-party-2026'")).n,
           (await one("select status from public.parties where id = 'evt-bassment-004'")).status], [0, 0, 'published'],
        'seed down removes the city parties and republishes the demo party');
    await db.exec(await migration('202612140001_host_party_approval.down.sql'));
    equal([(await one("select to_regclass('public.host_party_requests') as t")).t,
           (await one("select count(*)::int as n from pg_trigger where tgname in ('host_party_published', 'party_admins_cap')")).n],
        [null, 0], 'host down removes the table and triggers');
    await login(admin);
    equal(await rpc('select public.party_admin_set($1, $2, true)', [ev.eid, 'r6@x.com']), { ok: true }, 'party_admin_set back to the uncapped body');

    console.log(`\nhost party: ${checks} checks passed`);
} catch (e) {
    console.error(e);
    process.exitCode = 1;
}
