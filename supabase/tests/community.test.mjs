// Community migration tests — isolated PGlite, never connects to the live project.
// Run: PGLITE_MODULE=/path/to/@electric-sql/pglite/dist/index.js node supabase/tests/community.test.mjs
// The live tables this migration builds on (parties, profiles, partner_blocks, profile_age, the
// rate-limit trigger) are stubbed here with the same columns and behaviour as the live project.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
const { PGlite } = await import(pathToFileURL(process.env.PGLITE_MODULE).href);
const db = new PGlite();

const a = '11111111-1111-4111-8111-111111111111';   // adult
const b = '22222222-2222-4222-8222-222222222222';   // adult
const c = '33333333-3333-4333-8333-333333333333';   // adult, blocked by a
const kid = '44444444-4444-4444-8444-444444444444'; // under 18
let checks = 0;

function ok(label) { checks++; console.log(`  ✓ ${label}`); }
function equal(actual, expected, label) { assert.deepEqual(actual, expected); ok(label); }
async function rejects(sql, params, label, code = '42501') {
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

try {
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
    `);
    for (const [id, name, born] of [[a, 'Asha', '1995-01-01'], [b, 'Bilal', '1996-02-02'], [c, 'Chen', '1997-03-03'], [kid, 'Kid', '2015-01-01']]) {
        await db.query('insert into auth.users values ($1)', [id]);
        await db.query("insert into public.profiles(id, display_name, email, phone) values ($1, $2, 'secret@x.com', '9999999999')", [id, name]);
        await db.query('insert into public.profile_age values ($1, $2)', [id, born]);
    }
    await db.exec(`
        insert into public.parties values
          ('void-frequency', 'VOID FREQUENCY', 'Warehouse 7', 'Delhi', now() + interval '2 days', now() + interval '2 days 6 hours', 'published'),
          ('old-night', 'OLD NIGHT', 'Club', 'Delhi', now() - interval '3 days', now() - interval '2 days', 'published'),
          ('secret-draft', 'DRAFT', 'Club', 'Mumbai', now() + interval '5 days', now() + interval '5 days 4 hours', 'draft');
        insert into public.partner_blocks values ('${a}', '${c}');
    `);

    await db.exec(await readFile(new URL('../migrations/202612130001_community.sql', import.meta.url), 'utf8'));
    ok('migration applies');

    // ── Direct writes are refused ───────────────────────────────────────
    await login(a);
    await rejects(`insert into public.community_posts(author_id, kind, city, body) values ($1, 'buzz', 'Delhi', 'hi')`, [a],
        'clients cannot insert posts directly');
    await rejects(`insert into public.party_interest values ($1, 'void-frequency', 'going', now())`, [a],
        'clients cannot insert interest directly');
    await rejects(`update public.community_rides set seats = 8`, [], 'clients cannot update rides directly');

    // ── Age gate ───────────────────────────────────────────────────────
    await login(kid);
    await rejects(`select public.community_post($1, 'buzz', null, 'Delhi', 'general', 'hello')`, [uuid()],
        'under-18 cannot post');
    await db.exec('reset role; set role anon');
    await rejects(`select public.community_feed('buzz')`, [], 'anon cannot read the feed');
    await rejects(`select public.party_social_list(array['void-frequency'])`, [], 'anon cannot read card counts');

    // ── Interest ───────────────────────────────────────────────────────
    await login(a);
    equal((await rpc(`select public.party_set_interest('void-frequency', 'going')`)).ok, true, 'a marks going');
    await login(b);
    await rpc(`select public.party_set_interest('void-frequency', 'interested')`);
    let social = await rpc(`select public.party_social('void-frequency')`);
    equal([social.going, social.interested, social.my_status], [1, 1, 'interested'], 'counts and my status');
    await rpc(`select public.party_set_interest('void-frequency', 'going')`);
    social = await rpc(`select public.party_social('void-frequency')`);
    equal([social.going, social.interested], [2, 0], 'switching status recounts');
    equal((await rpc(`select public.party_set_interest('old-night', 'going')`)).code, 'PARTY_CLOSED', 'past party refused');
    equal((await rpc(`select public.party_set_interest('secret-draft', 'going')`)).code, 'PARTY_CLOSED', 'draft party refused');
    const ownRows = await db.query('select * from public.party_interest');
    equal(ownRows.rows.length, 1, 'interest rows: only my own are visible');

    // ── Posts ──────────────────────────────────────────────────────────
    await login(a);
    const p1 = uuid();
    equal((await rpc(`select public.community_post($1, 'discussion', 'void-frequency', null, 'venue', '  Is there parking?  ')`, [p1])).ok,
        true, 'a posts in event discussion');
    equal((await rpc(`select public.community_post($1, 'discussion', 'void-frequency', null, 'venue', 'Is there parking?')`, [p1])).ok,
        true, 'retry with same id is idempotent');
    equal((await rpc(`select public.community_post($1, 'discussion', null, 'Delhi', 'general', 'x')`, [uuid()])).code,
        'BAD_REQUEST', 'discussion needs a party');
    equal((await rpc(`select public.community_post($1, 'buzz', null, 'Delhi', 'general', '   ')`, [uuid()])).code,
        'BAD_REQUEST', 'empty body refused');
    equal((await rpc(`select public.community_post($1, 'buzz', 'secret-draft', null, 'general', 'leak')`, [uuid()])).code,
        'NOT_FOUND', 'cannot post on a draft party');
    await login(c);
    await rpc(`select public.community_post($1, 'buzz', null, 'Delhi', 'general', 'from c')`, [uuid()]);
    await login(b);
    await rpc(`select public.community_post($1, 'lost', null, 'Delhi', 'general', 'Lost a black jacket')`, [uuid()]);

    const many = await rpc(`select public.party_social_list(array['void-frequency', 'old-night', 'nope'])`);
    equal([many['void-frequency'].going, many['void-frequency'].discussion, many['old-night'].going, 'nope' in many],
        [2, 1, 0, false], 'party_social_list: counts per card, unknown ids skipped');
    equal(await rpc(`select public.party_social_list(array[]::text[])`), {}, 'party_social_list: empty input');
    await rejects(`select public.party_social_list(array(select g::text from generate_series(1, 101) g))`, [],
        'party_social_list: more than 100 ids refused', '22023');
    let feed = await rpc(`select public.community_feed('discussion', 'void-frequency')`);
    equal([feed.length, feed[0].body, feed[0].author.name, feed[0].city], [1, 'Is there parking?', 'Asha', 'Delhi'],
        'discussion feed: trimmed body, author name, party city');
    assert.equal(JSON.stringify(feed).includes('secret@x.com'), false); ok('feed never includes email');
    assert.equal(JSON.stringify(feed).includes('9999999999'), false); ok('feed never includes phone');
    equal((await rpc(`select public.community_feed('discussion', 'void-frequency', null, 'pricing')`)).length, 0, 'category filter');
    equal((await rpc(`select public.community_feed('lostfound', null, 'delhi')`)).length, 1, 'lost & found, city match ignores case');

    await login(a);
    feed = await rpc(`select public.community_feed('buzz', null, 'Delhi')`);
    equal(feed.length, 0, 'a does not see posts from c, whom a blocked');
    equal((await db.query(`select count(*)::int n from public.community_posts where author_id = $1`, [c])).rows[0].n, 0,
        'RLS hides blocked author rows from realtime too');
    await login(c);
    equal((await rpc(`select public.community_feed('discussion', 'void-frequency')`)).length, 0, 'block works both ways');

    await login(b);
    equal((await rpc(`select public.community_toggle_like($1)`, [p1])).liked, true, 'like');
    feed = await rpc(`select public.community_feed('discussion', 'void-frequency')`);
    equal([feed[0].likes, feed[0].liked], [1, true], 'like counted');
    equal((await rpc(`select public.community_toggle_like($1)`, [p1])).liked, false, 'unlike');
    equal((await rpc(`select public.community_delete_post($1)`, [p1])).ok, false, 'cannot delete someone else\'s post');
    await login(a);
    equal((await rpc(`select public.community_delete_post($1)`, [p1])).ok, true, 'author deletes own post');

    // ── Crews ──────────────────────────────────────────────────────────
    await login(a);
    const crew = await rpc(`select public.community_create_crew('void-frequency', 'Warehouse gang', true)`);
    equal([crew.ok, crew.invite_code.length], [true, 6], 'crew created with 6-char invite code');
    equal((await rpc(`select public.community_create_crew('old-night', 'late', false)`)).code, 'PARTY_CLOSED', 'no crews for past parties');
    await login(b);
    equal((await rpc(`select public.community_group($1)`, [crew.id])).code, 'NOT_MEMBER', 'non-member cannot open group');
    await rejects(`select public.community_group_messages($1)`, [crew.id], 'non-member cannot read messages');
    equal((await rpc(`select public.community_crews('void-frequency')`))[0].joined, false, 'open crew listed');
    equal((await rpc(`select public.community_join_group(null, $1)`, [crew.id])).ok, true, 'b joins open crew');
    const m1 = uuid();
    equal((await rpc(`select public.community_send($1, $2, 'see you there')`, [crew.id, m1])).ok, true, 'b sends');
    await rpc(`select public.community_send($1, $2, 'see you there')`, [crew.id, m1]);
    await login(a);
    let msgs = await rpc(`select public.community_group_messages($1)`, [crew.id]);
    equal([msgs.length, msgs[0].sender.name, msgs[0].is_mine], [1, 'Bilal', false], 'a reads b\'s message once (idempotent send)');
    equal((await rpc(`select public.community_my_groups()`))[0].last_message, 'see you there', 'my groups shows last message');
    await login(c);
    equal((await rpc(`select public.community_join_group($1)`, [crew.invite_code])).code, 'NOT_FOUND', 'blocked user cannot join by code');
    equal((await rpc(`select public.community_send($1, $2, 'hi')`, [crew.id, uuid()])).code, 'NOT_MEMBER', 'non-member cannot send');
    await login(a);
    equal((await rpc(`select public.community_leave_group($1)`, [crew.id])).ok, true, 'owner leaves');
    await login(b);
    equal((await rpc(`select public.community_group($1)`, [crew.id])).group.is_owner, true, 'ownership passes to next member');

    // ── Rides ──────────────────────────────────────────────────────────
    await login(a);
    const depart = new Date(Date.now() + 36 * 3600e3).toISOString();
    const ride = await rpc(`select public.community_offer_ride('void-frequency', 'car', 'Hauz Khas', $1, 1, 200, 'AC car')`, [depart]);
    equal(ride.ok, true, 'a offers a 1-seat ride');
    equal((await rpc(`select public.community_offer_ride('void-frequency', 'rocket', 'x', $1, 1)`, [depart])).field, 'mode', 'bad mode refused');
    equal((await rpc(`select public.community_offer_ride('void-frequency', 'car', 'x', $1, 9)`, [depart])).field, 'seats', 'too many seats refused');
    equal((await rpc(`select public.community_request_seat($1)`, [ride.id])).code, 'OWN_RIDE', 'driver cannot request own seat');
    await login(b);
    equal((await rpc(`select public.community_request_seat($1, 'near metro')`, [ride.id])).ok, true, 'b requests a seat');
    equal((await rpc(`select public.community_ride_requests($1)`, [ride.id])).length, 0, 'b cannot see the driver\'s request list');
    equal((await rpc(`select public.community_answer_seat($1, $2, true)`, [ride.id, b])).code, 'NOT_FOUND', 'b cannot accept own request');
    await login(a);
    equal((await rpc(`select public.community_ride_requests($1)`, [ride.id]))[0].rider.name, 'Bilal', 'driver sees request');
    equal((await rpc(`select public.community_answer_seat($1, $2, true)`, [ride.id, b])).ok, true, 'driver accepts');
    await login(b);
    let rides = await rpc(`select public.community_rides('void-frequency')`);
    equal([rides[0].taken, rides[0].my_request, rides[0].driver.name], [1, 'accepted', 'Asha'], 'ride shows taken seat');
    equal((await rpc(`select public.community_group($1)`, [ride.group_id])).ok, true, 'accepted rider is in the ride group');
    await login(c);
    equal((await rpc(`select public.community_rides('void-frequency')`)).length, 0, 'blocked user does not see the ride');
    equal((await rpc(`select public.community_request_seat($1)`, [ride.id])).code, 'NOT_FOUND', 'blocked user cannot request');
    await login(b);
    await rpc(`select public.community_request_seat($1, null, true)`, [ride.id]);
    equal((await rpc(`select public.community_group($1)`, [ride.group_id])).code, 'NOT_MEMBER', 'cancelling leaves the ride group');
    equal((await rpc(`select public.community_rides(null, null, array['train','bus','flight'])`)).length, 0, 'travel filter excludes cars');

    // ── Tickets ────────────────────────────────────────────────────────
    await login(a);
    const listing = await rpc(`select public.community_list_ticket('void-frequency', 'GA', 2, 1500, 'Cannot make it')`);
    equal(listing.ok, true, 'a lists 2 tickets');
    equal((await rpc(`select public.community_list_ticket('void-frequency', 'GA', 11, 1500)`)).field, 'quantity', 'quantity cap');
    equal((await rpc(`select public.community_list_ticket('void-frequency', 'GA', 1, -5)`)).field, 'price', 'negative price refused');
    equal((await rpc(`select public.community_contact_seller($1)`, [listing.id])).code, 'OWN_LISTING', 'seller cannot contact self');
    await login(b);
    equal((await rpc(`select public.community_listings(null, 'Delhi', 'price')`))[0].seller.name, 'Asha', 'listing visible by city');
    const chat = await rpc(`select public.community_contact_seller($1)`, [listing.id]);
    equal(chat.ok, true, 'buyer opens a chat');
    equal((await rpc(`select public.community_contact_seller($1)`, [listing.id])).id, chat.id, 'same chat reopens');
    equal((await rpc(`select public.community_set_listing($1, 'sold')`, [listing.id])).ok, false, 'buyer cannot mark sold');
    await login(a);
    equal((await rpc(`select public.community_group($1)`, [chat.id])).group.members.length, 2, 'seller is in the 2-person chat');
    equal((await rpc(`select public.community_set_listing($1, 'sold')`, [listing.id])).ok, true, 'seller marks sold');
    await login(b);
    equal((await rpc(`select public.community_listings('void-frequency')`)).length, 0, 'sold listing leaves the list');

    // ── Leaderboard ────────────────────────────────────────────────────
    const board = await rpc(`select public.community_leaderboard('Delhi')`);
    assert.ok(board.length >= 2 && board[0].points >= board[1].points); ok('leaderboard sorted by points');

    // ── Rate limit ─────────────────────────────────────────────────────
    await login(b);
    for (let i = 0; i < 9; i++) await rpc(`select public.community_post($1, 'buzz', null, 'Delhi', 'general', 'spam')`, [uuid()]);
    await rejects(`select public.community_post($1, 'buzz', null, 'Delhi', 'general', 'spam')`, [uuid()],
        'post rate limit (10 per 10 min)', '54000');

    console.log(`\ncommunity: ${checks} checks passed`);
} catch (e) {
    console.error(e);
    process.exitCode = 1;
}
