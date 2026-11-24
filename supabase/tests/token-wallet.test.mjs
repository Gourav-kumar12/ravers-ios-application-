// Isolated PostgreSQL/WASM tests. Never uses the hosted Supabase project.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
const { PGlite } = await import(pathToFileURL(process.env.PGLITE_MODULE).href);
const db = new PGlite();
const A = '11111111-1111-4111-8111-111111111111';
const B = '22222222-2222-4222-8222-222222222222';
const C = '33333333-3333-4333-8333-333333333333';
const deviceA = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const deviceB = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const deviceC = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const key = 'X'.repeat(124);
let checks = 0;
const eq = (a,b) => { assert.deepEqual(a,b); checks++; };
const reject = async action => { await assert.rejects(action); checks++; };
const one = async (sql,args=[]) => (await db.query(sql,args)).rows[0];
async function role(value, user=A) {
  await db.exec(`reset role; set role ${value}`);
  await db.query("select set_config('request.jwt.claim.sub',$1,false)",[user]);
}
async function snapshot(user=A,device=deviceA) { return (await one('select public.token_snapshot($1,$2) as value',[user,device])).value; }
async function reserve(user,device,wallet,amount,id=crypto.randomUUID()) {
  return (await one('select public.token_reserve($1,$2,$3,$4,$5) as value',[user,device,wallet,amount,id])).value;
}
async function settle(transfer,packet={ receipt:'test-only-receipt' },actor=B) {
  return (await one('select public.token_settle($1,$2,$3) as value',[actor,packet,transfer])).value;
}
const payment = (allowance, amount=100, sequence=1) => ({ id:crypto.randomUUID(),sender_id:allowance.user_id,
  recipient_id:B,sender_device_id:allowance.device_id,recipient_device_id:deviceB,wallet_id:allowance.wallet_id,
  event_id:allowance.event_id,allowance_id:allowance.id,amount,sequence });
try {
  await db.exec(`create role anon; create role authenticated; create role service_role bypassrls;
    create schema auth;
    create table auth.users(id uuid primary key,email_confirmed_at timestamptz,is_anonymous boolean default false);
    create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
    grant usage on schema auth,public to authenticated,anon,service_role;
    create table public.profiles(id uuid primary key,display_name text);
    insert into auth.users values('${A}',now(),false),('${B}',now(),false),('${C}',now(),false);
    insert into public.profiles values('${A}','Sender'),('${B}','Receiver'),('${C}','Third');`);
  await db.exec(await readFile(new URL('../migrations/202610230001_commerce.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../migrations/202611060001_token_wallet.sql',import.meta.url),'utf8'));
  await db.exec(`insert into public.token_event_policies(event_id,event_name,ends_at,received_expires_at,redemption_ends_at)
    values('event-1','First Event',now()+interval '1 day',now()+interval '4 days',now()+interval '3 days'),
          ('event-2','Second Event',now()+interval '2 days',now()+interval '5 days',now()+interval '4 days');
    insert into public.tickets(id,user_id,event_id,event,tier,quantity,total,payment_status,status)
    values(gen_random_uuid(),'${A}','event-1','{"id":"event-1","name":"First"}','{"price":1}',1,1,'paid','Confirmed'),
          (gen_random_uuid(),'${A}','event-2','{"id":"event-2","name":"Second"}','{"price":1}',1,1,'pending','Pending');`);
  await role('service_role');
  const register = async (u,d,k=key) => (await one('select public.token_register_device($1,$2,$3) as value',[u,d,k])).value;
  const identity = await register(A,deviceA);
  eq((await register(A,deviceA)).receiver_id,identity.receiver_id);
  await register(B,deviceB); await register(C,deviceC);
  await reject(() => register(B,deviceA));
  await reject(() => register(A,deviceA,'Y'.repeat(124)));
  let snap = await snapshot();
  eq(snap.wallets.length,1); eq(snap.wallets[0].balance,500);
  const wallet = snap.wallets[0].id;
  eq((await snapshot()).wallets[0].balance,500);
  eq((await one("select count(*)::int as n from public.token_ledger where kind='grant'")).n,1);
  await role('authenticated',B);
  eq((await db.query('select * from public.token_wallets')).rows.length,0);
  await reject(() => db.query('update public.token_wallets set balance=999999'));
  await reject(() => db.query('select * from public.token_issuer_keys'));
  await reject(() => reserve(A,deviceA,wallet,10));
  await reject(() => snapshot(A,deviceA));
  await reject(() => db.query("insert into public.token_event_policies(event_id,event_name,ends_at,received_expires_at,redemption_ends_at) values('fake','fake',now(),now(),now()+interval '1 day')"));
  await role('anon');
  await reject(() => db.query('select * from public.token_allowances'));
  await reject(() => db.query('select * from public.token_issuer_keys'));
  await role('service_role');
  await reject(() => reserve(A,deviceA,wallet,0));
  await reject(() => reserve(A,deviceA,wallet,-1));
  await reject(() => reserve(B,deviceB,wallet,100));
  await reject(() => reserve(A,deviceA,wallet,501));
  const requestID = crypto.randomUUID();
  const allowance = await reserve(A,deviceA,wallet,300,requestID);
  eq((await reserve(A,deviceA,wallet,300,requestID)).id,allowance.id);
  await reject(() => reserve(A,deviceA,wallet,299,requestID));
  eq((await snapshot()).wallets[0].reserved,300);
  await reject(() => reserve(A,deviceA,wallet,300));

  const first = payment(allowance);
  const packet = { receipt:'signed-and-validated-by-edge-in-production' };
  eq((await settle(first,packet)).status,'confirmed');
  eq((await settle(first,packet)).status,'confirmed');
  await reject(() => settle(first,{receipt:'changed'}));
  await reject(() => settle({...first,id:crypto.randomUUID()},packet,C));
  await reject(() => settle({...first,id:crypto.randomUUID()},packet,null));
  let source = (await snapshot()).wallets[0];
  eq([source.balance,source.reserved],[400,200]);
  let receiver = (await snapshot(B,deviceB)).wallets[0];
  eq([receiver.balance,receiver.event_id,receiver.kind],[100,'event-1','received']);
  eq((await settle(payment(allowance,20,1))).status,'rejected');
  eq((await settle(payment(allowance,250,2))).status,'rejected');
  eq((await snapshot(B,deviceB)).wallets[0].balance,100);
  await reject(() => settle({...payment(allowance),recipient_id:A,recipient_device_id:deviceA},packet,A));
  await reject(() => settle({...payment(allowance),event_id:'event-2'}));
  await reject(() => settle({...payment(allowance),amount:-1}));
  await reject(() => settle({...payment(allowance),sequence:0}));

  await db.exec('reset role');
  await db.query('update public.token_devices set revoked=true where id=$1',[deviceB]);
  await role('service_role');
  eq((await settle(payment(allowance,10,3))).status,'rejected');
  await db.exec('reset role');
  await db.query('update public.token_devices set revoked=false where id=$1',[deviceB]);
  await db.query("update public.tickets set payment_status='refunded' where id=(select ticket_id from public.token_wallets where id=$1)",[wallet]);
  await role('service_role');
  eq((await settle(payment(allowance,10,6))).status,'rejected');
  eq((await snapshot(B,deviceB)).wallets[0].balance,100);
  await db.exec('reset role');
  await db.query("update public.tickets set payment_status='paid' where id=(select ticket_id from public.token_wallets where id=$1)",[wallet]);
  await db.query("update public.token_event_policies set enabled=false where event_id='event-1'");
  await role('service_role');
  await reject(() => reserve(A,deviceA,wallet,10));
  eq((await settle(payment(allowance,10,7))).status,'rejected');
  await db.exec('reset role');
  await db.query("update public.token_event_policies set enabled=true where event_id='event-1'");
  // Expiring the ticket wallet hides/spends no new credits, while reserved
  // payments already delivered offline can still redeem within their window.
  await db.query("update public.token_wallets set expires_at=now()-interval '1 minute' where id=$1",[wallet]);
  await role('service_role');
  await reject(() => reserve(A,deviceA,wallet,1));
  source = (await snapshot()).wallets[0];
  eq([source.balance,source.reserved],[200,200]);
  eq((await settle(payment(allowance,50,4))).status,'confirmed');
  eq((await snapshot(B,deviceB)).wallets[0].balance,150);
  eq((await snapshot(B,deviceB)).wallets[0].expires_at,receiver.expires_at);
  // Further sharing never extends the original received-token expiry or event.
  const receivedAllowance = await reserve(B,deviceB,receiver.id,50);
  eq(receivedAllowance.received_expires_at,receiver.expires_at);
  const onward = {...payment(receivedAllowance,20),recipient_id:C,recipient_device_id:deviceC};
  eq((await settle(onward,packet,C)).status,'confirmed');
  const third = (await snapshot(C,deviceC)).wallets[0];
  eq([third.event_id,third.expires_at,third.balance],['event-1',receiver.expires_at,20]);

  // A destination constraint failure rolls back transfer, ledger and debit.
  await db.exec('reset role');
  await db.query('update public.token_wallets set balance=999999995 where id=$1',[third.id]);
  await role('service_role');
  const before = (await snapshot(B,deviceB)).wallets[0];
  const failing = {...payment(receivedAllowance,10,2),recipient_id:C,recipient_device_id:deviceC};
  await reject(() => settle(failing,packet,C));
  eq((await snapshot(B,deviceB)).wallets[0].balance,before.balance);
  eq((await one('select count(*)::int as n from public.token_transfers where id=$1',[failing.id])).n,0);

  await db.exec('reset role');
  await db.query("update public.token_allowances set expires_at=now()-interval '2 hours',redeem_until=now()-interval '1 hour' where id=$1",[allowance.id]);
  await role('service_role');
  source = (await snapshot()).wallets[0];
  eq([source.balance,source.reserved],[0,0]);
  eq((await settle(payment(allowance,10,5))).status,'rejected');
  eq((await snapshot()).wallets[0].balance,0); // No repeat ticket grant after expiry.
  await role('authenticated',A);
  eq((await db.query('select * from public.token_wallets')).rows.every(row=>row.user_id===A),true);
  eq((await db.query('select * from public.token_transfers')).rows.every(row=>row.sender_id===A||row.recipient_id===A),true);
  console.log(`PASS: ${checks} token database checks (grants, RLS, reservation retries, overspend, replay, expiry, revocation, onward expiry, rollback).`);
} catch(error) {
  console.error('FAIL:',error.message,'\n',error.internalQuery ?? error.stack?.split('\n').slice(0,5).join('\n'));
  process.exitCode=1;
} finally { await db.close(); }
