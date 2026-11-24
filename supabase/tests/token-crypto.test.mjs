import assert from 'node:assert/strict';
import { writeFile, readFile } from 'node:fs/promises';
import { base64, signDocument, signText, verifyText, verifyPacket, importPublic, receiptMessage, proofMessage } from '../functions/_shared/token-crypto.mjs';

let checks=0;
const eq=(a,b)=>{assert.deepEqual(a,b);checks++;};
const rejects=async action=>{await assert.rejects(action);checks++;};
const keys=()=>crypto.subtle.generateKey({name:'ECDSA',namedCurve:'P-256'},true,['sign','verify']);
const issuer=await keys(), sender=await keys(), recipient=await keys();
const exportPublic=async pair=>base64(await crypto.subtle.exportKey('spki',pair.publicKey));
const exportPrivate=async pair=>base64(await crypto.subtle.exportKey('pkcs8',pair.privateKey));
const project='token-test.supabase.co';
const A='11111111-1111-4111-8111-111111111111', B='22222222-2222-4222-8222-222222222222';
const DA='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', DB='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const wallet='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const expiry=Math.floor(Date.now()/1000)+86400;
const identity=async(user,device,pair,name)=>signDocument({version:1,kind:'identity',project,user_id:user,
  receiver_id:crypto.randomUUID(),device_id:device,public_key:await exportPublic(pair),display_name:name,expires_at:expiry},issuer.privateKey);
const senderIdentity=await identity(A,DA,sender,'Sender');
const recipientIdentity=await identity(B,DB,recipient,'Receiver');
const allowanceValue={version:1,kind:'allowance',project,id:crypto.randomUUID(),user_id:A,device_id:DA,wallet_id:wallet,
  event_id:'event-1',amount:300,expires_at:expiry,redeem_until:expiry+86400,received_expires_at:expiry+172800};
const allowance=await signDocument(allowanceValue,issuer.privateKey);
const transferValue={version:1,kind:'payment',project,id:crypto.randomUUID(),sender_id:A,recipient_id:B,
  sender_device_id:DA,recipient_device_id:DB,wallet_id:wallet,event_id:'event-1',allowance_id:allowanceValue.id,amount:50,sequence:1};
const transfer=await signDocument(transferValue,sender.privateKey);
const packet={sender:senderIdentity,recipient:recipientIdentity,allowance,transfer,
  receipt:await signText(receiptMessage(transfer),recipient.privateKey)};
eq((await verifyPacket(packet,issuer.publicKey,project)).amount,50);
await rejects(async()=>verifyPacket(packet,(await keys()).publicKey,project));
await rejects(()=>verifyPacket(packet,issuer.publicKey,'other.supabase.co'));
await rejects(()=>verifyPacket({...packet,receipt:null},issuer.publicKey,project));
await rejects(()=>verifyPacket({...packet,receipt:packet.transfer.signature},issuer.publicKey,project));
await rejects(()=>verifyPacket({...packet,transfer:{...transfer,payload:base64(new TextEncoder().encode('{}'))}},issuer.publicKey,project));
for(const change of [{amount:0},{amount:-1},{amount:1.5},{amount:301},{sequence:0},{sequence:1.1},
  {recipient_id:A},{recipient_device_id:DA},{wallet_id:crypto.randomUUID()},{event_id:'event-2'},
  {allowance_id:crypto.randomUUID()},{project:'wrong'},{version:2},{id:'not-a-uuid'}]) {
  const changed=await signDocument({...transferValue,...change},sender.privateKey);
  await rejects(()=>verifyPacket({...packet,transfer:changed,receipt:packet.receipt},issuer.publicKey,project));
}
const nonce=crypto.randomUUID();
const proof=await signText(proofMessage(nonce,DB),recipient.privateKey);
eq(await verifyText(proofMessage(nonce,DB),proof,recipient.publicKey),true);
eq(await verifyText(proofMessage(crypto.randomUUID(),DB),proof,recipient.publicKey),false);
eq(await verifyText(proofMessage(nonce,DA),proof,recipient.publicKey),false);
const fixture={project,user_id:A,recipient_id:B,wallet_id:wallet,device_id:DA,recipient_device_id:DB,
  issuer_public_key:await exportPublic(issuer),issuer_private_key:await exportPrivate(issuer),
  sender_private_key:await exportPrivate(sender),recipient_private_key:await exportPrivate(recipient),
  packet,proof,proof_nonce:nonce};
// Ephemeral test keys only, never deployment keys. Swift verifies this exact
// Node/WebCrypto packet; its signature is then checked back in Node below.
if(process.env.TOKEN_FIXTURE) await writeFile(process.env.TOKEN_FIXTURE,JSON.stringify(fixture));
if(process.env.SWIFT_SIGNATURE) {
  const output=JSON.parse(await readFile(process.env.SWIFT_SIGNATURE,'utf8'));
  const oldFixture=JSON.parse(await readFile(process.env.SWIFT_FIXTURE,'utf8'));
  eq(await verifyText(output.message,output.signature,await importPublic(oldFixture.packet.sender.public_key ??
    JSON.parse(Buffer.from(oldFixture.packet.sender.payload,'base64').toString()).public_key)),true);
}
console.log(`PASS: ${checks} token cryptography checks (P-256 signatures, tampering, device binding, receiver receipt, project scope, amount and sequence validation).`);
