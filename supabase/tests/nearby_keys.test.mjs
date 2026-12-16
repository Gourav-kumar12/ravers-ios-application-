// Nearby identity keys migration tests. Isolated PGlite, never connects to the live project.
// Run: PGLITE_MODULE=/path/to/@electric-sql/pglite/dist/index.js node supabase/tests/nearby_keys.test.mjs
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
function ok(label) { checks++; console.log(`  ok ${label}`); }
function equal(actual, expected, label) { assert.deepEqual(actual, expected); ok(label); }
async function rejects(sql, params, label, code) {
    await assert.rejects(() => db.query(sql, params), e => !code || e.code === code);
    ok(label);
}
async function login(id) {
    await db.exec('reset role; set role authenticated');
    await db.query("select set_config('request.jwt.claim.sub',$1,false)", [id ?? '']);
}
// A valid-looking key: "B" + 86 base64 chars + "=".
const key = (ch) => 'B' + ch.repeat(86) + '=';
const keysFor = async (users) =>
    (await db.query('select user_id, public_key from public.nearby_keys($1::uuid[])', [users])).rows;

const migration = new URL('../migrations/202612150001_nearby_identity_keys.sql', import.meta.url);
const down = new URL('../migrations/202612150001_nearby_identity_keys.down.sql', import.meta.url);

await db.exec(`
    create role anon; create role authenticated;
    create schema auth;
    create table auth.users(id uuid primary key);
    create function auth.uid() returns uuid language sql stable as
        $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    grant usage on schema auth, public to authenticated, anon;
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
`);
for (const [id, born] of [[a, '1995-01-01'], [b, '1996-02-02'], [c, '1997-03-03'], [kid, '2015-01-01']]) {
    await db.query('insert into auth.users values ($1)', [id]);
    await db.query('insert into public.profile_age values ($1,$2)', [id, born]);
}
await db.query('insert into public.partner_blocks values ($1,$2)', [a, c]);

const sql = await readFile(migration, 'utf8');
assert.ok(/^[\x00-\x7F]*$/.test(sql), 'migration must be plain ASCII'); ok('migration is plain ASCII');
await db.exec(sql);
await db.exec(sql); ok('migration can run twice');

// Registering
await login(b);
await db.query('select public.nearby_key_register($1)', [key('b')]);
await db.query('select public.nearby_key_register($1)', [key('b')]);   // same key again: refresh, no duplicate
await login(c);
await db.query('select public.nearby_key_register($1)', [key('c')]);
await login(a);
await db.query('select public.nearby_key_register($1)', [key('a')]);
equal(await keysFor([b]), [{ user_id: b, public_key: key('b') }], 'adult sees a registered key, once');

for (const bad of ['', 'A' + 'a'.repeat(86) + '=', key('a').slice(0, 80), key('a') + 'x', 'B' + '*'.repeat(86) + '=']) {
    await rejects('select public.nearby_key_register($1)', [bad], `rejects malformed key "${bad.slice(0, 12)}..."`, '22023');
}
await rejects('select public.nearby_key_register($1)', [null], 'rejects null key', '22023');

// Max 3 phones per account: the oldest drops off.
await login(b);
for (const ch of ['d', 'e', 'f']) {
    await db.query('select public.nearby_key_register($1)', [key(ch)]);
}
await login(a);
const bKeys = (await keysFor([b])).map(r => r.public_key).sort();
equal(bKeys, [key('d'), key('e'), key('f')].sort(), 'only the newest 3 keys are kept');

// Blocking, self, limits
equal(await keysFor([c]), [], 'keys of someone I blocked are hidden');
await login(c);
equal(await keysFor([a]), [], 'keys of someone who blocked me are hidden');
await login(a);
equal(await keysFor([a]), [], 'my own key is not returned');
equal(await keysFor([]), [], 'empty list returns nothing');
const many = Array.from({ length: 101 }, () => crypto.randomUUID());
await rejects('select * from public.nearby_keys($1::uuid[])', [many], 'more than 100 ids is refused', '22023');
equal(await keysFor(many.slice(0, 100)), [], '100 unknown ids is fine');

// Who may call
await login(kid);
await rejects('select public.nearby_key_register($1)', [key('k')], 'under-18 cannot register', '42501');
await rejects('select * from public.nearby_keys($1::uuid[])', [[b]], 'under-18 cannot read keys', '42501');
await login(null);
await rejects('select public.nearby_key_register($1)', [key('k')], 'signed-out caller cannot register', '42501');
await db.exec('reset role; set role anon');
await rejects('select * from public.nearby_keys($1::uuid[])', [[b]], 'anon has no execute grant', '42501');
await rejects('select public.nearby_key_register($1)', [key('k')], 'anon cannot register', '42501');

// The table itself is closed to clients.
await login(a);
await rejects('select * from social_private.nearby_keys', [], 'authenticated cannot read the table directly', '42501');
await rejects('insert into social_private.nearby_keys values ($1,$2)', [a, key('z')], 'authenticated cannot insert directly', '42501');

// Deleting an account removes its keys.
await db.exec('reset role');
await db.query('delete from auth.users where id = $1', [c]);
equal((await db.query('select count(*)::int n from social_private.nearby_keys where user_id = $1', [c])).rows[0].n, 0,
      'account deletion removes its keys');

// Down migration
const downSql = await readFile(down, 'utf8');
assert.ok(/^[\x00-\x7F]*$/.test(downSql)); ok('down migration is plain ASCII');
await db.exec(downSql);
equal((await db.query("select to_regclass('social_private.nearby_keys') r")).rows[0].r, null, 'down migration removes the table');
await db.exec(sql); ok('migration re-applies after down');

console.log(`nearby keys: ${checks} checks passed`);
