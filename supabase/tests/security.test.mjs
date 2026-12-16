// Security regression tests — isolated PGlite, never connects to the live project.
// Covers fixes applied in the mobile-security-audit:
//   M2: search_path = '' on trigger functions (search-path injection hardening)
//   L2: partner_eligible requires paid orders, not pending
//   RLS: payment-marking restricted to service_role only
//   RLS: orders/tickets not writable by other authenticated users
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
const { PGlite } = await import(pathToFileURL(process.env.PGLITE_MODULE).href);
const db = new PGlite();

const a = '11111111-1111-4111-8111-111111111111';
const b = '22222222-2222-4222-8222-222222222222';
let checks = 0;

function ok(label) { checks++; console.log(`  ✓ ${label}`); }
function equal(actual, expected, label) { assert.deepEqual(actual, expected); ok(label); }
async function reject(sql, params = [], code = '42501') {
    await assert.rejects(() => db.query(sql, params), e => !code || e.code === code);
    checks++;
}
async function login(id) {
    await db.exec('reset role; set role authenticated');
    await db.query("select set_config('request.jwt.claim.sub',$1,false)", [id]);
}

try {
    // ── Shared schema setup ────────────────────────────────────────────────
    await db.exec(`
        create role anon; create role authenticated; create role service_role bypassrls;
        create schema auth;
        create table auth.users(id uuid primary key, email text,
            email_confirmed_at timestamptz, is_anonymous boolean default false);
        create function auth.uid() returns uuid language sql stable as
            $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
        grant usage on schema auth,public to authenticated,anon;
        -- Minimal Supabase storage stub so profiles.sql can create its bucket + policies.
        create schema storage;
        create table storage.buckets(id text primary key, name text, public boolean,
            allowed_mime_types text[], file_size_limit bigint);
        create table storage.objects(id uuid primary key default gen_random_uuid(), bucket_id text, name text);
        alter table storage.objects enable row level security;
        create function storage.foldername(name text) returns text[] language sql immutable as
            $$ select string_to_array(name, '/') $$;
    `);
    for (const [i, id] of [a, b].entries()) {
        await db.query("insert into auth.users values($1,$2,now(),false)",
            [id, `user${i}@example.com`]);
    }
    await db.exec(await readFile(new URL('../migrations/202610150001_profiles.sql', import.meta.url), 'utf8'));
    for (const [i, id] of [a, b].entries()) {
        await db.query(`insert into public.profiles(id,handle,display_name,is_discoverable,is_profile_complete,email,phone,city,personality)
            values($1,$3,$2,true,true,'u@example.com','9999999999','Delhi','Night Owl')`, [id, `Raver ${i}`, `raver_test${i}`]);
        await db.query("insert into public.profile_preferences(user_id,genres,favorite_artists,show_my_area) values($1,'{}','{}',true)", [id]);
    }
    await db.exec(await readFile(new URL('../migrations/202610230001_commerce.sql', import.meta.url), 'utf8'));

    // ── M2: search_path = '' on profile trigger functions ─────────────────
    // Verify the fixed migration sets search_path='' (not 'public') on both trigger functions.
    {
        const { rows } = await db.query(`
            select proname, proconfig
            from pg_proc
            where proname in ('touch_updated_at','create_profile_for_new_auth_user')
              and pronamespace = 'public'::regnamespace
            order by proname
        `);
        for (const row of rows) {
            const config = row.proconfig ?? [];
            const sp = config.find(c => c.startsWith('search_path='));
            assert.ok(sp === 'search_path=' || sp === 'search_path=""', `${row.proname}: expected search_path='', got ${sp}`);
            ok(`${row.proname} has search_path=''`);
        }
    }

    // ── L2: partner_eligible requires paid, not pending orders ────────────
    await db.exec(await readFile(new URL('../migrations/202610310001_social.sql', import.meta.url), 'utf8'));

    // Insert a PENDING order for user A (should NOT grant partner access after fix).
    const item = [{ id: 'item1', product: { id: 'p1', price: 500 }, quantity: 1 }];
    await db.exec('reset role');
    await db.query(
        `insert into public.orders(id,user_id,items,shipping_address,total,payment_method,payment_status,checkout_source)
         values(gen_random_uuid(),$1,$2,'{}',500,'upi','pending','direct')`,
        [a, JSON.stringify(item)]
    );

    // A pending order must NOT satisfy partner_eligible (security fix L2).
    await login(a);
    await reject(
        "select public.get_partner_candidates()",
        [],
        '42501'  // should raise "Partner access requires an eligible purchase"
    );
    ok('pending order does NOT grant partner access (L2 fix verified)');

    // Upgrading to paid grants access.
    await db.exec("reset role; update public.orders set payment_status='paid' where user_id='" + a + "'");

    // Insert paid order for B so B also becomes eligible.
    await db.exec('reset role');
    await db.query(
        `insert into public.orders(id,user_id,items,shipping_address,total,payment_method,payment_status,checkout_source)
         values(gen_random_uuid(),$1,$2,'{}',500,'upi','paid','direct')`,
        [b, JSON.stringify(item)]
    );

    await login(a);
    const { rows: candidates } = await db.query('select * from public.get_partner_candidates()');
    equal(candidates.length, 1, 'paid order grants partner access');

    // ── RLS: authenticated users cannot mark their own orders paid ─────────
    await login(a);
    const { rows: myOrders } = await db.query('select id from public.orders where user_id=$1 limit 1', [a]);
    const orderId = myOrders[0]?.id;
    if (orderId) {
        // UPDATE is not granted to authenticated on orders (only service_role can confirm payments).
        await reject(
            "update public.orders set payment_status='paid' where id=$1",
            [orderId],
            '42501'
        );
        ok('authenticated user cannot self-mark order as paid');
    }

    // ── RLS: authenticated users cannot read other users' orders ──────────
    await login(b);
    const { rows: shouldBeEmpty } = await db.query('select id from public.orders where user_id=$1', [a]);
    equal(shouldBeEmpty.length, 0, "user B cannot read user A's orders");

    // ── C1: clients cannot create orders/tickets directly with their own total ──
    await db.exec(`reset role;
        create schema if not exists wallet;
        create table wallet.catalog_prices(kind text, ref text, price bigint, primary key(kind, ref));
        insert into wallet.catalog_prices values ('product','hoodie',3499);
        create table if not exists public.token_catalog(kind text, item_id text, variant_id text default '',
            price integer, snapshot jsonb, active boolean default true, stock integer, ends_at timestamptz,
            primary key(kind, item_id, variant_id));`);
    await db.exec(await readFile(new URL('../migrations/202611240001_order_gateway_payments.sql', import.meta.url), 'utf8'));
    await db.exec(await readFile(new URL('../migrations/202611280002_checkout_price_and_access_hardening.sql', import.meta.url), 'utf8'));
    await login(a);
    await reject(
        `insert into public.orders(id,user_id,items,shipping_address,total,payment_method,checkout_source)
         values(gen_random_uuid(),$1,'[{"id":"x","product":{"id":"hoodie","price":1},"quantity":1}]','{}',1,'upi','direct')`,
        [a]
    );
    ok('authenticated user cannot insert an order with a self-chosen total');
    await reject(
        `insert into public.tickets(id,user_id,event_id,event,tier,quantity,total)
         values(gen_random_uuid(),$1,'e1','{"id":"e1"}','{"price":1}',1,1)`,
        [a]
    );
    ok('authenticated user cannot insert a ticket with a self-chosen total');

    // ── C2: online checkout uses the server price, never the phone's ──────
    await db.exec('reset role; set role service_role');
    const addr = JSON.stringify({ name: 'A', phone: '9999999999', line: 'L', city: 'C', pincode: '110001' });
    const cheap = JSON.stringify([{ id: 'l1', product: { id: 'hoodie', price: 1 }, quantity: 1 }]);
    await reject(
        "select public.order_begin_gateway_payment($1, gen_random_uuid(), $2, $3, false, 'cashfree')",
        [a, cheap, addr], 'P0001'
    );
    ok('₹1 price for a ₹3499 product is rejected');
    const unknown = JSON.stringify([{ id: 'l1', product: { id: 'not-in-catalog', price: 1 }, quantity: 1 }]);
    await reject(
        "select public.order_begin_gateway_payment($1, gen_random_uuid(), $2, $3, false, 'cashfree')",
        [a, unknown, addr], 'P0001'
    );
    ok('product missing from the server catalog cannot be sold');
    const fair = JSON.stringify([{ id: 'l1', product: { id: 'hoodie', price: 3499 }, quantity: 2 }]);
    const { rows: [begun] } = await db.query(
        "select (public.order_begin_gateway_payment($1, gen_random_uuid(), $2, $3, false, 'cashfree')).total",
        [a, fair, addr]
    );
    equal(begun.total, 6998, 'correct price is accepted and total is computed on the server');

    // ── RLS: anon role has no access to any financial tables ──────────────
    await db.exec('reset role; set role anon');
    await reject('select * from public.orders');
    await reject('select * from public.tickets');
    await reject('select * from public.vault_items');
    ok('anon role cannot access orders, tickets, or vault_items');

    console.log(`\nPASS: ${checks} security regression checks (search_path hardening, partner eligibility, payment RLS, row isolation, anon denial).`);
} finally {
    await db.close();
}
