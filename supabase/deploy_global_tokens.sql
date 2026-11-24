-- Generated from the three versioned migrations; applies atomically.
-- Run in the intended Supabase project as its trusted operator.
begin;
-- 202611160001_global_tokens.sql
-- Global tokens. Independent of legacy event credits and the pre-existing wallet schema.
-- Safe to re-run. No existing balances, roles, payments or event data are rewritten.
create table if not exists public.token_admins (
 user_id uuid primary key references auth.users(id) on delete cascade,
 created_at timestamptz not null default now()
);
create table if not exists public.token_accounts (
 user_id uuid primary key references auth.users(id) on delete cascade,
 email text not null,
 balance bigint not null default 0 check(balance between 0 and 1000000000),
 reserved bigint not null default 0 check(reserved between 0 and balance),
 total_added bigint not null default 0 check(total_added>=0),
 total_sent bigint not null default 0 check(total_sent>=0),
 total_received bigint not null default 0 check(total_received>=0),
 total_spent bigint not null default 0 check(total_spent>=0),
 updated_at timestamptz not null default now()
);
create table if not exists public.token_receiver_approvals (
 user_id uuid primary key references auth.users(id) on delete cascade,
 email text not null,
 enabled boolean not null default false,
 approved_by uuid references auth.users(id),
 updated_at timestamptz not null default now()
);
create table if not exists public.token_topups (
 id uuid primary key,
 user_id uuid not null references auth.users(id),
 amount integer not null check(amount between 1 and 1000000),
 status text not null default 'pending' check(status in ('pending','confirmed','rejected','cancelled')),
 payment_reference text,
 reviewed_by uuid references auth.users(id),
 created_at timestamptz not null default now(),
 reviewed_at timestamptz
);
create unique index if not exists token_topup_payment_reference on public.token_topups(lower(btrim(payment_reference))) where status='confirmed';
create table if not exists public.token_payment_intents (
 id uuid primary key,
 sender_id uuid not null references auth.users(id),
 recipient_id uuid references auth.users(id),
 amount integer not null check(amount between 1 and 1000000),
 secret text not null default (replace(gen_random_uuid()::text,'-','')||replace(gen_random_uuid()::text,'-','')),
 status text not null default 'pending' check(status in ('pending','confirmed','cancelled','expired')),
 expires_at timestamptz not null,
 created_at timestamptz not null default now(),
 confirmed_at timestamptz,
 check(sender_id is distinct from recipient_id),
 check((status='confirmed') = (recipient_id is not null))
);
create index if not exists token_intent_pending on public.token_payment_intents(sender_id,expires_at) where status='pending';
create table if not exists public.token_account_ledger (
 id bigint generated always as identity primary key,
 user_id uuid not null references auth.users(id),
 reference_id uuid not null,
 kind text not null check(kind in ('added','sent','received','purchase')),
 amount bigint not null check(amount<>0),
 balance_after bigint not null check(balance_after>=0),
 created_at timestamptz not null default now(),
 unique(user_id,reference_id,kind)
);
create table if not exists public.token_admin_audit (
 id bigint generated always as identity primary key,
 actor_id uuid references auth.users(id),
 action text not null,
 subject_id uuid not null,
 details jsonb not null,
 created_at timestamptz not null default now()
);
-- Canonical prices and snapshots are written by administrators, never by buyers.
create table if not exists public.token_catalog (
 kind text not null check(kind in ('product','ticket')),
 item_id text not null,
 variant_id text not null default '',
 price integer not null check(price between 1 and 1000000),
 snapshot jsonb not null,
 active boolean not null default true,
 stock integer check(stock>=0),
 ends_at timestamptz,
 primary key(kind,item_id,variant_id)
);
create table if not exists public.token_purchases (
 id uuid primary key,
 user_id uuid not null references auth.users(id),
 kind text not null check(kind in ('product','ticket')),
 amount bigint not null check(amount>0),
 payload jsonb not null,
 result jsonb not null,
 created_at timestamptz not null default now()
);

create or replace function public.global_token_actor() returns uuid
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not exists(select 1 from auth.users where id=u and email_confirmed_at is not null and not coalesce(is_anonymous,false)) then
  raise exception 'Verified sign-in required.' using errcode='42501'; end if;
 return u;
end $$;
create or replace function public.global_token_is_admin() returns boolean
language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.token_admins where user_id=auth.uid())
$$;
create or replace function public.global_token_ensure(p_user uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
 insert into public.token_accounts(user_id,email)
 select id,lower(email) from auth.users where id=p_user and email_confirmed_at is not null and not coalesce(is_anonymous,false)
 on conflict(user_id) do nothing;
 if not exists(select 1 from public.token_accounts where user_id=p_user) then raise exception 'Verified account required.' using errcode='42501'; end if;
end $$;

-- Every mutation for a sender takes its account lock before locking intents.
create or replace function public.global_token_expire(p_user uuid) returns void
language plpgsql security definer set search_path='' as $$
declare released bigint;
begin
 perform 1 from public.token_accounts where user_id=p_user for update;
 with expired as (
  update public.token_payment_intents set status='expired'
  where sender_id=p_user and status='pending' and expires_at<=clock_timestamp() returning amount
 ) select coalesce(sum(amount),0) into released from expired;
 update public.token_accounts set reserved=reserved-released,updated_at=now() where user_id=p_user and released>0;
end $$;

create or replace function public.global_token_snapshot() returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=public.global_token_actor(); result jsonb;
begin
 perform public.global_token_ensure(u);
 perform public.global_token_expire(u);
 update public.token_accounts a set email=lower(v.email)
 from auth.users v where a.user_id=u and v.id=u and a.email is distinct from lower(v.email);
 select jsonb_build_object(
 'account',to_jsonb(a),
 'can_receive',exists(select 1 from public.token_receiver_approvals where user_id=u and enabled),
 'is_admin',public.global_token_is_admin(),
 'topups',coalesce((select jsonb_agg(to_jsonb(t)) from (select * from public.token_topups where user_id=u order by created_at desc limit 100) t),'[]'::jsonb),
 'payments',coalesce((select jsonb_agg(to_jsonb(t)) from (
  select id,sender_id,recipient_id,amount,status,expires_at,created_at,confirmed_at,
  case when sender_id=u and status='pending' then 'ravers-pay:v2:'||id::text||':'||secret else null end as qr
  from public.token_payment_intents where sender_id=u or recipient_id=u order by (status='pending' and sender_id=u) desc,created_at desc limit 110) t),'[]'::jsonb),
 'ledger',coalesce((select jsonb_agg(to_jsonb(t)) from (select * from public.token_account_ledger where user_id=u order by id desc limit 200) t),'[]'::jsonb)
 ) into result from public.token_accounts a where user_id=u;
 return result;
end $$;

create or replace function public.global_token_set_receiver(p_identifier text,p_enabled boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=public.global_token_actor(); u auth.users; result public.token_receiver_approvals;
begin
 if not public.global_token_is_admin() then raise exception 'Only a token administrator can approve receivers.' using errcode='42501'; end if;
 if p_enabled is null or length(btrim(p_identifier)) not between 1 and 320 then raise exception 'Enter a registered email or user ID.'; end if;
 select * into u from auth.users where lower(email)=lower(btrim(p_identifier)) or id::text=lower(btrim(p_identifier));
 if not found or u.email_confirmed_at is null or coalesce(u.is_anonymous,false) then raise exception 'No verified account found. Ask this person to sign in first.'; end if;
 insert into public.token_receiver_approvals(user_id,email,enabled,approved_by)
 values(u.id,lower(u.email),p_enabled,actor)
 on conflict(user_id) do update set email=excluded.email,enabled=excluded.enabled,approved_by=actor,updated_at=now()
 returning * into result;
 insert into public.token_admin_audit(actor_id,action,subject_id,details) values(actor,'receiver_permission',u.id,jsonb_build_object('enabled',p_enabled));
 return to_jsonb(result);
end $$;

create or replace function public.global_token_request_topup(p_id uuid,p_amount integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=public.global_token_actor(); t public.token_topups;
begin
 if p_id is null or p_amount is null or p_amount not between 1 and 1000000 then raise exception 'Enter 1 to 1,000,000 whole tokens.'; end if;
 perform public.global_token_ensure(u);
 perform 1 from public.token_accounts where user_id=u for update;
 select * into t from public.token_topups where id=p_id;
 if found then
  if t.user_id<>u or t.amount<>p_amount then raise exception 'Top-up request ID was reused.'; end if;
  return to_jsonb(t);
 end if;
 if (select count(*) from public.token_topups where user_id=u and status='pending')>=5 then raise exception 'You already have five pending top-ups. Wait for review or cancel one.'; end if;
 insert into public.token_topups(id,user_id,amount) values(p_id,u,p_amount) returning * into t;
 return to_jsonb(t);
end $$;
create or replace function public.global_token_review_topup(p_id uuid,p_confirm boolean,p_reference text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=public.global_token_actor(); t public.token_topups; b bigint;
begin
 if not public.global_token_is_admin() then raise exception 'Only a token administrator can confirm payment.' using errcode='42501'; end if;
 if p_confirm is null then raise exception 'Choose confirm or reject.'; end if;
 select * into t from public.token_topups where id=p_id for update;
 if not found then raise exception 'Top-up not found.'; end if;
 if t.status<>'pending' then
  if (p_confirm and t.status='confirmed' and t.payment_reference=btrim(p_reference)) or (not p_confirm and t.status='rejected') then return to_jsonb(t); end if;
  raise exception 'This top-up was already reviewed or cancelled.';
 end if;
 if p_confirm and coalesce(length(btrim(p_reference)),0) not between 3 and 200 then raise exception 'Enter the independently verified payment reference.'; end if;
 update public.token_topups set status=case when p_confirm then 'confirmed' else 'rejected' end,
 payment_reference=case when p_confirm then btrim(p_reference) else null end, reviewed_by=actor,reviewed_at=now() where id=p_id returning * into t;
 if p_confirm then
  update public.token_accounts set balance=balance+t.amount,total_added=total_added+t.amount,updated_at=now() where user_id=t.user_id returning balance into b;
  insert into public.token_account_ledger(user_id,reference_id,kind,amount,balance_after) values(t.user_id,t.id,'added',t.amount,b);
 end if;
 insert into public.token_admin_audit(actor_id,action,subject_id,details) values(actor,'review_topup',t.user_id,jsonb_build_object('id',t.id,'status',t.status,'amount',t.amount));
 return to_jsonb(t);
end $$;
create or replace function public.global_token_cancel_topup(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare u uuid:=public.global_token_actor();
begin
 update public.token_topups set status='cancelled' where id=p_id and user_id=u and status='pending';
end $$;

create or replace function public.global_token_create_payment(p_id uuid,p_amount integer,p_minutes integer default 5) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=public.global_token_actor(); t public.token_payment_intents; a public.token_accounts;
begin
 if p_id is null or p_amount is null or p_amount not between 1 and 1000000 or p_minutes is null or p_minutes not between 1 and 15 then raise exception 'Choose 1 to 1,000,000 whole tokens and 1 to 15 minutes.'; end if;
 perform public.global_token_ensure(u);
 perform public.global_token_expire(u);
 select * into a from public.token_accounts where user_id=u for update;
 select * into t from public.token_payment_intents where id=p_id;
 if found then
  if t.sender_id<>u or t.amount<>p_amount then raise exception 'Payment request ID was reused.'; end if;
 else
  if a.balance-a.reserved<p_amount then raise exception 'Insufficient available tokens. Cancel pending QRs or add tokens.'; end if;
  if (select count(*) from public.token_payment_intents where sender_id=u and status='pending')>=10 then raise exception 'Cancel an existing payment QR first.'; end if;
  insert into public.token_payment_intents(id,sender_id,amount,expires_at) values(p_id,u,p_amount,clock_timestamp()+make_interval(mins=>p_minutes)) returning * into t;
  update public.token_accounts set reserved=reserved+p_amount,updated_at=now() where user_id=u;
 end if;
 return (to_jsonb(t)-'secret')||jsonb_build_object('qr',case when t.status='pending' then 'ravers-pay:v2:'||t.id::text||':'||t.secret else null end);
end $$;
create or replace function public.global_token_cancel_payment(p_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=public.global_token_actor(); t public.token_payment_intents;
begin
 perform public.global_token_ensure(u);
 perform public.global_token_expire(u);
 select * into t from public.token_payment_intents where id=p_id and sender_id=u for update;
 if not found then raise exception 'Payment not found.'; end if;
 if t.status='pending' then
  update public.token_payment_intents set status='cancelled' where id=t.id returning * into t;
  update public.token_accounts set reserved=reserved-t.amount,updated_at=now() where user_id=u;
 end if;
 return to_jsonb(t)-'secret';
end $$;

create or replace function public.global_token_redeem(p_qr text,p_confirm boolean default false) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=public.global_token_actor(); t public.token_payment_intents; sender uuid; b bigint; current_email text;
begin
 if p_qr is null or p_qr !~ '^ravers-pay:v2:[0-9a-f-]{36}:[0-9a-f]{64}$' or p_confirm is null then raise exception 'This is not a valid Ravers payment QR.'; end if;
 -- Lock permission until completion, so revocation serializes with receipt.
 perform 1 from public.token_receiver_approvals where user_id=u and enabled for share;
 if not found then raise exception 'Your account is not approved to receive tokens.' using errcode='42501'; end if;
 select sender_id into sender from public.token_payment_intents where id=split_part(p_qr,':',3)::uuid and secret=split_part(p_qr,':',4);
 if sender is null then raise exception 'Payment QR not found.'; end if;
 if sender=u then raise exception 'You cannot receive your own payment.'; end if;
 perform public.global_token_ensure(u);
 -- Deterministic account order prevents cross-payments deadlocking.
 perform 1 from public.token_accounts where user_id in (sender,u) order by user_id for update;
 perform public.global_token_expire(sender);
 select * into t from public.token_payment_intents where id=split_part(p_qr,':',3)::uuid for update;
 if t.status='confirmed' then
  if t.recipient_id<>u then raise exception 'This QR was already received by another account.'; end if;
  return to_jsonb(t)-'secret';
 end if;
 if t.status<>'pending' then return to_jsonb(t)-'secret'; end if;
 if not p_confirm then return to_jsonb(t)-'secret'; end if;
 update public.token_accounts set balance=balance-t.amount,reserved=reserved-t.amount,total_sent=total_sent+t.amount,updated_at=now() where user_id=sender returning balance into b;
 insert into public.token_account_ledger(user_id,reference_id,kind,amount,balance_after) values(sender,t.id,'sent',-t.amount,b);
 update public.token_accounts set balance=balance+t.amount,total_received=total_received+t.amount,updated_at=now() where user_id=u returning balance into b;
 insert into public.token_account_ledger(user_id,reference_id,kind,amount,balance_after) values(u,t.id,'received',t.amount,b);
 update public.token_payment_intents set status='confirmed',recipient_id=u,confirmed_at=now() where id=t.id returning * into t;
 return to_jsonb(t)-'secret';
end $$;

create or replace function public.global_token_admin_data() returns jsonb
language plpgsql security definer set search_path='' as $$
begin
 perform public.global_token_actor();
 if not public.global_token_is_admin() then raise exception 'Token administrator required.' using errcode='42501'; end if;
 return jsonb_build_object(
 'receivers',coalesce((select jsonb_agg(to_jsonb(x)) from (select r.*,coalesce(a.balance,0) as balance,coalesce(a.total_received,0) as total_received from public.token_receiver_approvals r left join public.token_accounts a using(user_id) order by r.updated_at desc limit 500) x),'[]'::jsonb),
 'topups',coalesce((select jsonb_agg(to_jsonb(x)) from (select t.*,a.email from public.token_topups t join public.token_accounts a using(user_id) where t.status='pending' order by t.created_at limit 200) x),'[]'::jsonb));
end $$;

-- Do not grant users direct writes, including self-approval and balance edits.
do $$ declare name text; fn record;
begin
 foreach name in array array['token_admins','token_accounts','token_receiver_approvals','token_topups','token_payment_intents','token_account_ledger','token_admin_audit','token_catalog','token_purchases'] loop
  execute format('alter table public.%I enable row level security',name);
  execute format('revoke all on public.%I from public,anon,authenticated',name);
  execute format('grant all on public.%I to service_role',name);
 end loop;
 for fn in select oid::regprocedure as signature from pg_proc where pronamespace='public'::regnamespace and proname like 'global_token_%' loop
  execute format('revoke all on function %s from public,anon,authenticated',fn.signature);
 end loop;
end $$;
grant execute on function public.global_token_snapshot(),public.global_token_set_receiver(text,boolean),public.global_token_request_topup(uuid,integer),public.global_token_review_topup(uuid,boolean,text),public.global_token_cancel_topup(uuid),public.global_token_create_payment(uuid,integer,integer),public.global_token_cancel_payment(uuid),public.global_token_redeem(text,boolean),public.global_token_admin_data() to authenticated;
notify pgrst,'reload schema';


-- 202611160002_token_checkout.sql
-- Allow token-funded purchases alongside the unchanged card/UPI flows.
alter table public.orders drop constraint if exists orders_payment_method_check;
alter table public.orders add constraint orders_payment_method_check check(payment_method in ('upi','card','tokens'));
alter table public.tickets add column if not exists payment_method text;
alter table public.tickets drop constraint if exists tickets_payment_method_check;
alter table public.tickets add constraint tickets_payment_method_check check(payment_method is null or payment_method in ('upi','card','tokens'));

create or replace function public.global_token_checkout(p_id uuid,p_kind text,p_payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=public.global_token_actor(); a public.token_accounts; old public.token_purchases;
 c public.token_catalog; line jsonb; lines jsonb:='[]'; canonical jsonb; total_value bigint:=0;
 qty integer; sz text; saved jsonb; existing public.tickets; cart public.vault_items;
begin
 if p_id is null or p_kind is null or p_kind not in ('product','ticket') or p_payload is null then raise exception 'Invalid purchase request.'; end if;
 perform public.global_token_ensure(u);
 perform public.global_token_expire(u);
 select * into a from public.token_accounts where user_id=u for update;
 select * into old from public.token_purchases where id=p_id;
 if found then
  if old.user_id<>u or old.kind<>p_kind or old.payload<>p_payload then raise exception 'Purchase request ID was reused.'; end if;
  return old.result;
 end if;
 if p_kind='product' then
  if jsonb_typeof(p_payload->'items') is distinct from 'array' or jsonb_array_length(p_payload->'items') not between 1 and 100
   or (select count(distinct value->>'id') from jsonb_array_elements(p_payload->'items'))<>jsonb_array_length(p_payload->'items') then raise exception 'Check your order items.'; end if;
  if jsonb_typeof(p_payload->'address') is distinct from 'object' or exists(select 1 from unnest(array['name','phone','line','city','pincode']) f where length(btrim(coalesce(p_payload->'address'->>f,''))) not between 1 and 500)
   or jsonb_typeof(p_payload->'from_vault') is distinct from 'boolean' then raise exception 'Check your delivery address.'; end if;
  -- Stable ordering prevents simultaneous baskets locking catalog rows in reverse.
  for line in select value from jsonb_array_elements(p_payload->'items') order by value->'product'->>'id',value->>'id' loop
   if coalesce(line->>'quantity','') !~ '^[0-9]{1,2}$' or (line->>'quantity')::int not between 1 and 99 or coalesce(length(line->>'id'),0) not between 1 and 500 then raise exception 'Invalid quantity.'; end if;
   qty:=(line->>'quantity')::int;
   select * into c from public.token_catalog where kind='product' and item_id=line->'product'->>'id' and variant_id='' for update;
   if not found or not c.active then raise exception 'This product is not available for token checkout. Contact support.'; end if;
   if c.snapshot->>'id' is distinct from c.item_id or (c.snapshot->>'price')::int<>c.price then raise exception 'Catalog configuration needs attention.'; end if;
   sz:=line->>'size';
   if jsonb_typeof(c.snapshot->'sizes')='array' and jsonb_array_length(c.snapshot->'sizes')>0 then
    if sz is null or not (c.snapshot->'sizes' ? sz) then raise exception 'Choose an available size.'; end if;
   elsif sz is not null then raise exception 'This product has no size selection.'; end if;
   if c.stock is not null and c.stock<qty then raise exception 'Insufficient stock.'; end if;
   if (p_payload->>'from_vault')::boolean then
    select * into cart from public.vault_items where user_id=u and id=line->>'id' for update;
    if not found or cart.quantity<>qty or cart.product<>line->'product' or cart.size is distinct from sz then raise exception 'Your Vault changed. Refresh before checkout.'; end if;
   end if;
   if (line->'product'->>'price')::int is distinct from c.price then raise exception 'The product price changed. Refresh before paying.'; end if;
   canonical:=jsonb_build_object('id',line->>'id','product',c.snapshot,'size',sz,'quantity',qty);
   lines:=lines||jsonb_build_array(canonical);
   total_value:=total_value+c.price::bigint*qty;
   update public.token_catalog set stock=stock-qty where kind=c.kind and item_id=c.item_id and variant_id=c.variant_id and stock is not null;
  end loop;
  if total_value>a.balance-a.reserved then raise exception 'Insufficient available tokens.'; end if;
  insert into public.orders(id,user_id,items,shipping_address,total,payment_method,payment_status,status,checkout_source)
   values(p_id,u,lines,p_payload->'address',total_value,'tokens','paid','Confirmed',case when (p_payload->>'from_vault')::boolean then 'vault' else 'direct' end)
   returning to_jsonb(orders.*) into saved;
  if (p_payload->>'from_vault')::boolean then delete from public.vault_items where user_id=u and id in (select value->>'id' from jsonb_array_elements(lines)); end if;
 else
  select * into existing from public.tickets where user_id=u and event_id=p_payload->'event'->>'id' for update;
  if found and existing.payment_status='paid' then raise exception 'You already have a paid ticket for this event.'; end if;
  select * into c from public.token_catalog where kind='ticket' and item_id=p_payload->'event'->>'id' and variant_id=p_payload->'tier'->>'id' for update;
  if not found or not c.active or c.ends_at is null or c.ends_at<=clock_timestamp() then raise exception 'This ticket is not available for token checkout. Contact support.'; end if;
  if c.stock is not null and c.stock<1 then raise exception 'This tier is sold out.'; end if;
  if c.snapshot->'event'->>'id' is distinct from c.item_id or c.snapshot->'tier'->>'id' is distinct from c.variant_id or (c.snapshot->'tier'->>'price')::int is distinct from c.price then raise exception 'Catalog configuration needs attention.'; end if;
  if (p_payload->'tier'->>'price')::int is distinct from c.price then raise exception 'The ticket price changed. Refresh before paying.'; end if;
  total_value:=c.price;
  if total_value>a.balance-a.reserved then raise exception 'Insufficient available tokens.'; end if;
  if existing.id is not null then
   if existing.payment_status<>'pending' or existing.status<>'Pending' then raise exception 'This booking cannot be paid again.'; end if;
   update public.tickets set tier=c.snapshot->'tier',event=c.snapshot->'event',total=c.price,quantity=1,payment_method='tokens',payment_status='paid',status='Confirmed',code='RV-'||replace(gen_random_uuid()::text,'-','') where id=existing.id returning to_jsonb(tickets.*) into saved;
  else
   insert into public.tickets(id,user_id,event_id,event,tier,quantity,total,payment_method,payment_status,status,code)
    values(p_id,u,c.item_id,c.snapshot->'event',c.snapshot->'tier',1,c.price,'tokens','paid','Confirmed','RV-'||replace(gen_random_uuid()::text,'-','')) returning to_jsonb(tickets.*) into saved;
  end if;
  update public.token_catalog set stock=stock-1 where kind=c.kind and item_id=c.item_id and variant_id=c.variant_id and stock is not null;
 end if;
 update public.token_accounts set balance=balance-total_value,total_spent=total_spent+total_value,updated_at=now() where user_id=u returning * into a;
 insert into public.token_account_ledger(user_id,reference_id,kind,amount,balance_after) values(u,p_id,'purchase',-total_value,a.balance);
 insert into public.token_purchases(id,user_id,kind,amount,payload,result) values(p_id,u,p_kind,total_value,p_payload,saved);
 return saved;
end $$;
revoke all on function public.global_token_checkout(uuid,text,jsonb) from public,anon;
grant execute on function public.global_token_checkout(uuid,text,jsonb) to authenticated;
notify pgrst,'reload schema';


-- 202611160003_token_profile_totals.sql
alter table public.profiles add column if not exists token_balance bigint not null default 0;
alter table public.profiles add column if not exists token_reserved bigint not null default 0;
alter table public.profiles add column if not exists token_total_added bigint not null default 0;
alter table public.profiles add column if not exists token_total_sent bigint not null default 0;
alter table public.profiles add column if not exists token_total_received bigint not null default 0;
alter table public.profiles add column if not exists token_total_spent bigint not null default 0;
-- Guard against self-edits even if profiles has a table-wide UPDATE grant.
create or replace function public.guard_profile_token_totals() returns trigger
language plpgsql set search_path='' as $$
begin
 if current_user not in ('postgres','supabase_admin','service_role') then
  if tg_op='INSERT' then
   if (new.token_balance,new.token_reserved,new.token_total_added,new.token_total_sent,new.token_total_received,new.token_total_spent)
      is distinct from (0::bigint,0::bigint,0::bigint,0::bigint,0::bigint,0::bigint) then raise exception 'Token totals are managed by the wallet service.' using errcode='42501'; end if;
  elsif (new.token_balance,new.token_reserved,new.token_total_added,new.token_total_sent,new.token_total_received,new.token_total_spent)
    is distinct from (old.token_balance,old.token_reserved,old.token_total_added,old.token_total_sent,old.token_total_received,old.token_total_spent) then
   raise exception 'Token totals are managed by the wallet service.' using errcode='42501';
  end if;
 end if;
 return new;
end $$;
drop trigger if exists guard_profile_token_totals on public.profiles;
create trigger guard_profile_token_totals before insert or update on public.profiles for each row execute function public.guard_profile_token_totals();
create or replace function public.sync_profile_token_totals() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 update public.profiles set token_balance=new.balance,token_reserved=new.reserved,
 token_total_added=new.total_added,token_total_sent=new.total_sent,token_total_received=new.total_received,token_total_spent=new.total_spent
 where id=new.user_id;
 return new;
end $$;
drop trigger if exists sync_profile_token_totals on public.token_accounts;
create trigger sync_profile_token_totals after insert or update on public.token_accounts for each row execute function public.sync_profile_token_totals();
update public.profiles p set token_balance=a.balance,token_reserved=a.reserved,token_total_added=a.total_added,
 token_total_sent=a.total_sent,token_total_received=a.total_received,token_total_spent=a.total_spent from public.token_accounts a where p.id=a.user_id;
revoke all on function public.guard_profile_token_totals(),public.sync_profile_token_totals() from public,anon,authenticated;
create or replace view public.token_receiver_summary with(security_invoker=true) as
 select r.user_id,r.email,r.enabled,r.approved_by,r.updated_at,
 coalesce(a.balance,0) as balance,coalesce(a.reserved,0) as reserved,
 coalesce(a.total_received,0) as total_received,coalesce(a.total_added,0) as total_added,
 coalesce(a.total_sent,0) as total_sent,coalesce(a.total_spent,0) as total_spent
 from public.token_receiver_approvals r left join public.token_accounts a using(user_id);
revoke all on public.token_receiver_summary from public,anon,authenticated;
grant select on public.token_receiver_summary to service_role;
notify pgrst,'reload schema';


-- Run once as the trusted project operator, after the 20261116 migrations.
-- These are the two administrator emails explicitly requested by the owner.
-- Unregistered, anonymous or unverified accounts are never elevated.
insert into public.token_admins(user_id)
select id from auth.users
where lower(email) in ('gk082522@gmail.com','milindhero1342003@gmail.com')
  and email_confirmed_at is not null and not coalesce(is_anonymous,false)
on conflict do nothing;

-- Inspect this result: a missing account must sign in and verify its email first.
select requested.email, u.id as user_id,
       coalesce(u.email_confirmed_at is not null,false) as email_verified,
       a.user_id is not null as token_admin_enabled
from (values ('gk082522@gmail.com'),('milindhero1342003@gmail.com')) as requested(email)
left join auth.users u on lower(u.email)=requested.email
left join public.token_admins a on a.user_id=u.id;

commit;
