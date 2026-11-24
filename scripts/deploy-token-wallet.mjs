// Optional deployment path when using a Supabase management access token.
// No credentials are stored, printed or included in the iOS application.
import { readFile } from 'node:fs/promises';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
const reference=process.argv[2];
const token=process.env.SUPABASE_ACCESS_TOKEN;
const functionOnly=process.argv.includes('--function-only');
if(!reference || !/^[a-z0-9]{20}$/.test(reference) || !token) {
  console.error('Usage: set SUPABASE_ACCESS_TOKEN locally, then node scripts/deploy-token-wallet.mjs PROJECT_REF [--function-only]');
  process.exit(1);
}
const root=fileURLToPath(new URL('../',import.meta.url));
async function query(sql) {
  const response=await fetch(`https://api.supabase.com/v1/projects/${reference}/database/query`,{
    method:'POST',headers:{Authorization:`Bearer ${token}`,'Content-Type':'application/json'},body:JSON.stringify({query:sql})});
  if(!response.ok) throw Error(`Supabase management query failed (${response.status}). Check project access; credentials were not printed.`);
  return response.json();
}
try {
  if(!functionOnly) {
    const tables=await query("select tablename from pg_tables where schemaname='public' and tablename like 'token_%'");
    if(tables.length) throw Error('Existing token tables found. Review them before applying a migration. Use --function-only only when this migration is already installed.');
    const columns=await query("select table_name,column_name from information_schema.columns where table_schema='public' and table_name in ('tickets','profiles')");
    for(const [table,names] of Object.entries({tickets:['id','user_id','event_id','payment_status','status'],profiles:['id','display_name']})) {
      if(!names.every(name=>columns.some(row=>row.table_name===table&&row.column_name===name))) {
        throw Error(`The ${table} schema differs from this repository. Review it before applying the migration.`);
      }
    }
    await query(await readFile(new URL('../supabase/migrations/202611060001_token_wallet.sql',import.meta.url),'utf8'));
    const installed=await query("select tablename from pg_tables where schemaname='public' and tablename like 'token_%'");
    if(installed.length!==8) throw Error('Token migration verification failed. Inspect the live schema before retrying.');
    console.log('Verified all 8 token tables. Existing purchases were not modified.');
  }
  const child=spawn('npx',['--yes','supabase','functions','deploy','token-wallet','--project-ref',reference,'--use-api'],{cwd:root,env:process.env,stdio:'inherit'});
  child.on('error',error=>{console.error(error.message);process.exitCode=1;});
  child.on('exit',code=>{process.exitCode=code??1;if(code===0)console.log('Token function deployed. Configure trusted event policies before issuing credits.');});
} catch(error) { console.error(error.message); process.exitCode=1; }
