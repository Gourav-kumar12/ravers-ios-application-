// Offline Groups migration tests. Isolated PGlite, never connects to the live project.
// Run: PGLITE_MODULE=/path/to/@electric-sql/pglite/dist/index.js node supabase/tests/offline_groups.test.mjs
// Applies the live Community migrations first (same as the live project), then 202612150002.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
const { PGlite } = await import(pathToFileURL(process.env.PGLITE_MODULE).href);
const db = new PGlite();

const a = '11111111-1111-4111-8111-111111111111';   // adult, makes the squad
const b = '22222222-2222-4222-8222-222222222222';   // adult, joins
const c = '33333333-3333-4333-8333-333333333333';   // adult, blocked by a
const d = '55555555-5555-4555-8555-555555555555';   // adult, never joins
const kid = '44444444-4444-4444-8444-444444444444'; // under 18
let checks = 0;
function ok(label) { checks++; console.log(`  ok ${label}`); }
function equal(actual, expected, label) { assert.deepEqual(actual, expected); ok(label); }
async function rejects(sql, params, label, code) {
    await assert.rejects(() => db.query(sql, params), e => !code || e.code === code);
    ok(label);
}
async function login(id) {
    await db.exec('reset role; set role authenticated');
    await db.query("select set_config('request.jwt.claim.sub',$1,false)", [id]);
}
async function rpc(sql, params = []) {
    const r = await db.query(sql, params);
    return Object.values(r.rows[0])[0];
}
const uuid = () => crypto.randomUUID();
const send = (g, id, kind, extra = {}) => rpc(
    `select public.community_send_item($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)`,
    [g, id, kind, extra.body ?? null, extra.media ?? null, extra.sticker ?? null, extra.lat ?? null, extra.lng ?? null,
     extra.at ?? null, extra.pk ?? null, extra.sig ?? null]);
const PK = 'B' + 'k'.repeat(86) + '=';
const SIG = 's'.repeat(86) + '==';
const file = (name) => readFile(new URL(`../migrations/${name}`, import.meta.url), 'utf8');

await db.exec(`
    create role anon; create role authenticated; create role service_role bypassrls;
    create schema auth;
    create table auth.users(id uuid primary key);
    create function auth.uid() returns uuid language sql stable as
        $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    grant usage on schema auth, public to authenticated, anon;

    create table public.profiles(id uuid primary key references auth.users(id), display_name text not null default '',
        avatar_path text, email text not null default '', phone text not null default '');
    create table public.parties(id text primary key, name text not null, venue text not null, city text not null,
        starts_at timestamptz not null, ends_at timestamptz not null, status text not null default 'draft');

    create schema social_private;
    create table public.profile_age(user_id uuid primary key, birth_date date not null);
    create table public.partner_blocks(blocker_id uuid, blocked_id uuid, primary key (blocker_id, blocked_id));
    create function social_private.is_adult(p_user uuid) returns boolean
    language sql stable security definer set search_path = '' as $$
        select exists (select 1 from public.profile_age a
            where a.user_id = p_user and a.birth_date <= (current_date - interval '18 years')::date);
    $$;
    create function social_private.blocked_between(p_a uuid, p_b uuid) returns boolean
    language sql stable security definer set search_path = '' as $$
        select exists (select 1 from public.partner_blocks b
            where (b.blocker_id = p_a and b.blocked_id = p_b) or (b.blocker_id = p_b and b.blocked_id = p_a));
    $$;
    grant usage on schema social_private to authenticated;
    grant execute on function social_private.is_adult(uuid), social_private.blocked_between(uuid, uuid) to authenticated;

    create schema wallet_private;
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

    -- Supabase Storage, the parts these policies use.
    create schema storage;
    grant usage on schema storage to authenticated, anon;
    create table storage.buckets(id text primary key, name text not null, public boolean default false,
        file_size_limit bigint, allowed_mime_types text[]);
    create table storage.objects(id uuid primary key default gen_random_uuid(), bucket_id text references storage.buckets(id),
        name text not null, owner uuid default auth.uid(), unique (bucket_id, name));
    alter table storage.objects enable row level security;
    grant select, insert, update, delete on storage.objects to authenticated;
    insert into storage.buckets(id, name, public) values ('profile-images', 'profile-images', true);
`);
for (const [id, name, born] of [[a, 'Asha', '1995-01-01'], [b, 'Bilal', '1996-02-02'], [c, 'Chen', '1997-03-03'],
                                [d, 'Dev', '1998-04-04'], [kid, 'Kid', '2015-01-01']]) {
    await db.query('insert into auth.users values ($1)', [id]);
    await db.query("insert into public.profiles(id, display_name) values ($1, $2)", [id, name]);
    await db.query('insert into public.profile_age values ($1, $2)', [id, born]);
}
await db.exec(`
    insert into public.parties values
      ('void-frequency', 'VOID FREQUENCY', 'Warehouse 7', 'Delhi', now() + interval '2 days', now() + interval '2 days 6 hours', 'published'),
      ('old-night', 'OLD NIGHT', 'Club', 'Delhi', now() - interval '3 days', now() - interval '2 days', 'published');
    insert into public.partner_blocks values ('${a}', '${c}');
`);
await db.exec(await file('202612130001_community.sql'));
await db.exec(await file('202612130002_community_text_fix.sql'));

// A plain crew and a text message from before this migration.
await login(a);
const crew = (await rpc(`select public.community_create_crew('void-frequency', 'Old crew', false)`)).id;
const oldMsg = uuid();
equal((await rpc(`select public.community_send($1, $2, 'before the upgrade')`, [crew, oldMsg])).ok, true, 'old message sent before migration');

const up = await file('202612150002_offline_groups.sql');
assert.ok(/^[\x00-\x7F]*$/.test(up)); ok('migration is plain ASCII');
await db.exec('reset role');
await db.exec(up);
await db.exec(up); ok('migration applies, and can run twice');

// ---- Old Community behaviour still works ----
await login(a);
let msgs = await rpc(`select public.community_group_messages($1)`, [crew]);
equal([msgs[0].id, msgs[0].kind, msgs[0].body], [oldMsg, 'text', 'before the upgrade'], 'old message reads back as text');
equal((await rpc(`select public.community_send($1, $2, 'old send still works')`, [crew, uuid()])).ok, true, 'old community_send still works');
equal((await rpc(`select public.community_send($1, $2, '   ')`, [crew, uuid()])).code, 'BAD_REQUEST', 'old send still refuses empty text');

// ---- Create and join ----
equal((await rpc(`select public.community_create_squad('   ')`)).field, 'name', 'squad needs a name');
equal((await rpc(`select public.community_create_squad('Old', 'old-night')`)).code, 'PARTY_CLOSED', 'squad for a past party refused');
const made = await rpc(`select public.community_create_squad('  Front left speaker  ')`);
equal(made.ok, true, 'adult makes a squad without a party');
const sq = made.id;
const code = made.invite_code;
const withParty = await rpc(`select public.community_create_squad('VF squad', 'void-frequency')`);
equal(withParty.ok, true, 'squad can be tied to a live party');
let g = (await rpc(`select public.community_group($1)`, [sq])).group;
equal([g.kind, g.name, g.is_open, g.max_members, g.invite_code], ['squad', 'Front left speaker', false, 30, code],
      'squad is private, 30 max, owner sees its code');

await login(b);
equal((await rpc(`select public.community_join_group(null, $1)`, [sq])).code, 'NOT_FOUND', 'a squad cannot be joined by id');
equal((await rpc(`select public.community_group($1)`, [sq])).code, 'NOT_MEMBER', 'non-member cannot read the squad');
const joined = await rpc(`select public.community_join_group($1)`, [code.toLowerCase() + ' ']);
equal([joined.ok, joined.id, joined.kind], [true, sq, 'squad'], 'invite code joins the squad (any case, spaces trimmed)');
g = (await rpc(`select public.community_group($1)`, [sq])).group;
equal([g.members.length, g.invite_code], [2, code], 'member sees members and the code to share');
await login(c);
equal((await rpc(`select public.community_join_group($1)`, [code])).code, 'NOT_FOUND', 'someone the owner blocked cannot join');
await login(kid);
await rejects(`select public.community_join_group($1)`, [code], 'under-18 cannot join', '42501');
await rejects(`select public.community_create_squad('kids')`, [], 'under-18 cannot make a squad', '42501');
await db.exec('reset role; set role anon');
await rejects(`select public.community_create_squad('x')`, [], 'anon cannot make a squad', '42501');
await rejects(`select public.community_send_item($1, $2, 'text', 'x')`, [sq, uuid()], 'anon cannot send', '42501');

// ---- Messages of every kind ----
await login(b);
const t1 = uuid();
equal((await send(sq, t1, 'text', { body: '  meet at the bar  ' })).ok, true, 'text message');
equal((await send(sq, t1, 'text', { body: 'meet at the bar' })).ok, true, 'same id again is stored once');
equal((await send(sq, uuid(), 'text', { body: '   ' })).field, 'body', 'empty text refused');
equal((await send(sq, uuid(), 'sticker', { sticker: 'drop_fire' })).ok, true, 'sticker message');
equal((await send(sq, uuid(), 'sticker', { sticker: 'Bad Sticker!' })).field, 'sticker', 'bad sticker id refused');
equal((await send(sq, uuid(), 'location', { lat: 19.0760123456, lng: 72.8777, body: 'Gate 2' })).ok, true, 'location message');
equal((await send(sq, uuid(), 'location', { lat: 91, lng: 0 })).field, 'location', 'impossible latitude refused');
equal((await send(sq, uuid(), 'location', { lat: 10 })).field, 'location', 'location needs both numbers');
equal((await send(sq, uuid(), 'video', { body: 'x' })).field, 'kind', 'unknown kind refused');
const signed = uuid();
equal((await send(sq, signed, 'text', { body: 'signed', pk: PK, sig: SIG })).ok, true, 'message with a proof');
equal((await send(sq, uuid(), 'text', { body: 'half', pk: PK })).field, 'sig', 'key without signature refused');
equal((await send(sq, uuid(), 'text', { body: 'bad', pk: PK, sig: 'short==' })).field, 'sig', 'malformed signature refused');
const old = new Date(Date.now() - 3600_000).toISOString();
const offline = uuid();
equal((await send(sq, offline, 'text', { body: 'written offline', at: old })).ok, true, 'offline message keeps its time');
const future = uuid();
await send(sq, future, 'text', { body: 'clock wrong', at: new Date(Date.now() + 86400_000).toISOString() });

// Photos: upload into the group's folder first.
const photoID = uuid();
const path = `${sq}/${photoID}.jpg`;
await db.query(`insert into storage.objects(bucket_id, name) values ('group-media', $1)`, [path]);
ok('member uploads a photo into the group folder');
equal((await send(sq, photoID, 'image', { media: path, body: 'the stage' })).ok, true, 'photo message');
equal((await send(sq, uuid(), 'image', { media: `${sq}/${uuid()}.jpg` })).field, 'media_path', 'photo that was never uploaded refused');
await rejects(`insert into storage.objects(bucket_id, name) values ('group-media', $1)`, [`${crew}/${uuid()}.jpg`],
              'cannot upload into a group I am not in', '42501');
await rejects(`insert into storage.objects(bucket_id, name) values ('group-media', $1)`, [`${sq}/../../x.jpg`],
              'odd file names refused', '42501');
await rejects(`insert into storage.objects(bucket_id, name) values ('group-media', $1)`, [`${sq}/${uuid()}.png`],
              'only .jpg names accepted', '42501');
equal((await db.query(`update storage.objects set name = $1 where name = $2 returning id`, [`${sq}/${uuid()}.jpg`, path])).rows.length, 0,
      'no update policy: a sent photo cannot be swapped');
equal((await db.query(`delete from storage.objects where name = $1 returning id`, [path])).rows.length, 0,
      'no delete policy: a sent photo cannot be removed');

await login(a);
msgs = await rpc(`select public.community_group_messages($1)`, [sq]);
const byId = Object.fromEntries(msgs.map(m => [m.id, m]));
equal(msgs.length, 7, 'members read every message once');
equal([byId[signed].pk, byId[signed].sig], [PK, SIG], 'proof reads back for offline relaying');
equal([byId[t1].pk, byId[t1].sig], [null, null], 'messages without a proof read back null');
equal([byId[t1].kind, byId[t1].body, byId[t1].is_mine], ['text', 'meet at the bar', false], 'text reads back cleaned');
const loc = msgs.find(m => m.kind === 'location');
equal([loc.lat, loc.lng, loc.body], [19.076012, 72.8777, 'Gate 2'], 'location rounded to 6 places');
equal(msgs.find(m => m.kind === 'sticker').sticker, 'drop_fire', 'sticker id reads back');
equal([byId[photoID].kind, byId[photoID].media_path, byId[photoID].body], ['image', path, 'the stage'], 'photo reads back');
assert.ok(Math.abs(new Date(byId[offline].sent_at) - new Date(old)) < 2000); ok('offline sent_at kept');
assert.ok(new Date(byId[future].sent_at) - Date.now() < 60_000); ok('a time in the future is replaced by now');
equal((await db.query(`select count(*)::int n from storage.objects where name = $1`, [path])).rows[0].n, 1, 'other members can see the photo');
const groups = await rpc(`select public.community_my_groups()`);
equal(groups.find(x => x.id === sq).last_message, 'Photo', 'my groups previews the latest (a photo)');
await login(b);
await send(sq, uuid(), 'sticker', { sticker: 'ok_hand' });
await login(a);
equal((await rpc(`select public.community_my_groups()`)).find(x => x.id === sq).last_message, 'Sticker', 'non-text preview is a word');

// Outsiders
await login(d);
await rejects(`select public.community_group_messages($1)`, [sq], 'non-member cannot read messages', '42501');
equal((await send(sq, uuid(), 'text', { body: 'let me in' })).code, 'NOT_MEMBER', 'non-member cannot send');
equal((await db.query(`select count(*)::int n from storage.objects where bucket_id = 'group-media'`)).rows[0].n, 0,
      'non-member cannot see the photos');
await rejects(`insert into public.community_group_messages(id, group_id, sender_id, body) values ($1, $2, $3, 'x')`,
              [uuid(), sq, d], 'clients cannot insert messages directly', '42501');

// Leaving: the member stops seeing photos.
await login(b);
await rpc(`select public.community_leave_group($1)`, [sq]);
equal((await db.query(`select count(*)::int n from storage.objects where bucket_id = 'group-media'`)).rows[0].n, 0,
      'after leaving, photos are hidden');

// Table checks hold for direct writes by the server too.
await db.exec('reset role');
await rejects(`insert into public.community_group_messages(id, group_id, sender_id, body, kind) values ($1, $2, $3, '', 'image')`,
              [uuid(), sq, a], 'an image row needs a valid path', '23514');
await rejects(`insert into public.community_group_messages(id, group_id, sender_id, body, kind, sticker) values ($1, $2, $3, '', 'sticker', null)`,
              [uuid(), sq, a], 'a sticker row needs a sticker', '23514');

// ---- Down migration ----
const down = await file('202612150002_offline_groups.down.sql');
assert.ok(/^[\x00-\x7F]*$/.test(down)); ok('down migration is plain ASCII');
await db.exec(down);
equal((await db.query(`select count(*)::int n from public.community_groups where kind = 'squad'`)).rows[0].n, 0, 'down removes squads');
await login(a);
msgs = await rpc(`select public.community_group_messages($1)`, [crew]);
equal(msgs.every(m => !('kind' in m)), true, 'down restores the original message reader');
equal((await rpc(`select public.community_send($1, $2, 'after down')`, [crew, uuid()])).ok, true, 'crews still work after down');
await db.exec('reset role');
await db.exec(up); ok('migration re-applies after down');

console.log(`offline groups: ${checks} checks passed`);
