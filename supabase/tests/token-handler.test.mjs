// Executes the actual TypeScript handler under Node, replacing only Supabase
// I/O and Deno's serving/environment adapters. Does not call the hosted project.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';
import { decode, importPublic, verifyDocument } from '../functions/_shared/token-crypto.mjs';
const fixture=JSON.parse(await readFile(process.env.TOKEN_FIXTURE,'utf8'));
const cryptoURL=new URL('../functions/_shared/token-crypto.mjs',import.meta.url).href;
let checks=0, calls=[], user, savedKey;
const eq=(a,b)=>{assert.deepEqual(a,b);checks++;};
const validUser=()=>({id:fixture.user_id,email_confirmed_at:new Date().toISOString(),is_anonymous:false});
const allowance=decode(fixture.packet.allowance);
const admin={auth:{getUser:async token=>({data:{user:token==='valid'?user:null},error:token==='valid'?null:{message:'invalid'}})},
  rpc:async(name,args)=>{
    calls.push({name,args});
    if(name==='token_register_device') return {data:decode(fixture.packet.sender),error:null};
    if(name==='token_snapshot') return {data:{wallets:[],allowances:[],transfers:[]},error:null};
    if(name==='token_reserve') return {data:{...allowance,spent:0,expires_at:new Date(allowance.expires_at*1000).toISOString(),
      redeem_until:new Date(allowance.redeem_until*1000).toISOString(),received_expires_at:new Date(allowance.received_expires_at*1000).toISOString()},error:null};
    if(name==='token_settle') return {data:{...args.p_transfer,status:'confirmed'},error:null};
    throw Error('Unexpected RPC');
  },
  from:name=>{
    assert.equal(name,'token_issuer_keys');
    return {select:()=>({eq:()=>({maybeSingle:async()=>({data:savedKey,error:null}),single:async()=>({data:savedKey,error:null})})}),
      upsert:async row=>{savedKey??=row;return {error:null};}};
  }
};
globalThis.__tokenHandlerClient=()=>admin;
let handler;
let withEnvironmentKeys=true;
globalThis.Deno={env:{get:name=>({SUPABASE_URL:`https://${fixture.project}`,SUPABASE_SERVICE_ROLE_KEY:'test-only-service-key',
  TOKEN_ISSUER_PRIVATE_KEY:withEnvironmentKeys?fixture.issuer_private_key:undefined,
  TOKEN_ISSUER_PUBLIC_KEY:withEnvironmentKeys?fixture.issuer_public_key:undefined})[name]},serve:value=>{handler=value;}};
let source=await readFile(new URL('../functions/token-wallet/index.ts',import.meta.url),'utf8');
source=source.replace(/import \{ createClient \} from 'npm:[^']+';/,"const createClient = globalThis.__tokenHandlerClient;")
  .replaceAll("'../_shared/token-crypto.mjs'",JSON.stringify(cryptoURL));
const javascript=stripTypeScriptTypes(source,{mode:'strip'});
async function load(suffix) { await import(`data:text/javascript;base64,${Buffer.from(javascript).toString('base64')}#${suffix}`); }
const request=(body,token='valid',method='POST')=>handler(new Request('https://test/token-wallet',{
  method,headers:token?{Authorization:`Bearer ${token}`}:{},body:method==='POST'?typeof body==='string'?body:JSON.stringify(body):undefined}));
user=validUser();
await load('configured-keys');
eq((await request(null,'valid','GET')).status,405);
eq((await request({},null)).status,401);
eq((await request({},'invalid')).status,401);
user={...validUser(),email_confirmed_at:null};eq((await request({})).status,401);
user={...validUser(),is_anonymous:true};eq((await request({})).status,401);
eq(calls.length,0);
user=validUser();
eq((await request('x'.repeat(64001))).status,413);
eq((await request('{malformed')).status,400);
eq((await request({action:'unknown'})).status,400);
const response=await request({action:'bootstrap',device_id:fixture.device_id,public_key:decode(fixture.packet.sender).public_key});
eq(response.status,200);
const bootstrap=await response.json();
eq((await verifyDocument(bootstrap.identity,await importPublic(bootstrap.issuer_key),'identity',fixture.project)).user_id,fixture.user_id);
eq(calls.filter(x=>x.name==='token_snapshot').length,1);
eq((await request({action:'reserve',device_id:fixture.device_id,wallet_id:fixture.wallet_id,request_id:allowance.id,amount:1.5})).status,400);
eq((await request({action:'reserve',device_id:fixture.device_id,wallet_id:fixture.wallet_id,request_id:allowance.id,amount:300})).status,200);
eq((await request({action:'settle',packet:{...fixture.packet,receipt:null}})).status,400);
eq(calls.filter(x=>x.name==='token_settle').length,0);
user={...validUser(),id:'33333333-3333-4333-8333-333333333333'};
eq((await request({action:'settle',packet:fixture.packet})).status,403);
eq(calls.filter(x=>x.name==='token_settle').length,0);
user=validUser();
eq((await request({action:'settle',packet:fixture.packet})).status,200);
eq(calls.filter(x=>x.name==='token_settle').length,1);
eq(calls.at(-1).args.p_actor,fixture.user_id);
// First-use issuer creation is backend-only and its private key never leaves.
withEnvironmentKeys=false; await load('persistent-backend-keys');
const first=await request({action:'bootstrap',device_id:fixture.device_id,public_key:decode(fixture.packet.sender).public_key});
eq(first.status,200);const content=await first.text();
eq(content.includes(savedKey.private_key),false);eq(content.includes('private_key'),false);
const stable=JSON.parse(content).issuer_key;
await load('second-edge-isolate');
const second=await (await request({action:'bootstrap',device_id:fixture.device_id,public_key:decode(fixture.packet.sender).public_key})).json();
eq(second.issuer_key,stable);
console.log(`PASS: ${checks} actual Edge-handler checks (verified auth, anonymous denial, malformed requests, actor ownership, signed settlement, durable private issuer keys).`);
