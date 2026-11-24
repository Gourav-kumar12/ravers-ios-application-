-- Funding is confirmed by a trusted payment gateway backend, never by an app
-- user or an administrator's approval button. Historical top-ups are retained.
begin;
alter table public.token_topups add column if not exists funding_source text not null default 'manual';
alter table public.token_topups add column if not exists gateway text;
alter table public.token_topups add column if not exists gateway_session_id text;
alter table public.token_topups add column if not exists gateway_payment_id text;
alter table public.token_topups add column if not exists checkout_url text;
alter table public.token_topups drop constraint if exists token_topups_status_check;
alter table public.token_topups add constraint token_topups_status_check check(status in ('pending','confirmed','rejected','cancelled','failed','expired'));
create unique index if not exists token_topup_gateway_session on public.token_topups(gateway,gateway_session_id) where gateway_session_id is not null;
create unique index if not exists token_topup_gateway_payment on public.token_topups(gateway,gateway_payment_id) where gateway_payment_id is not null;

create or replace function public.global_token_begin_paid_topup(p_user uuid,p_id uuid,p_amount integer,p_gateway text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare t public.token_topups;
begin
 if p_user is null or p_id is null or p_amount is null or p_amount not between 1 and 1000000
  or p_gateway is null or p_gateway !~ '^[a-z][a-z0-9_]{0,49}$' then raise exception 'Invalid payment request.'; end if;
 if not exists(select 1 from auth.users where id=p_user and email_confirmed_at is not null and not coalesce(is_anonymous,false)) then raise exception 'Verified account required.'; end if;
 perform public.global_token_ensure(p_user);
 perform 1 from public.token_accounts where user_id=p_user for update;
 select * into t from public.token_topups where id=p_id;
 if found then
  if t.user_id<>p_user or t.amount<>p_amount or t.funding_source<>'gateway' or t.gateway is distinct from p_gateway then raise exception 'Payment request ID was reused.'; end if;
  return to_jsonb(t);
 end if;
 if (select count(*) from public.token_topups where user_id=p_user and funding_source='gateway' and status='pending')>=5 then
  raise exception 'You already have pending payments. Continue an existing payment or check its status.'; end if;
 insert into public.token_topups(id,user_id,amount,funding_source,gateway)
 values(p_id,p_user,p_amount,'gateway',p_gateway) returning * into t;
 return to_jsonb(t);
end $$;

create or replace function public.global_token_attach_checkout(p_id uuid,p_session_id text,p_url text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare t public.token_topups;
begin
 if coalesce(length(p_session_id),0) not between 1 and 200 or coalesce(length(p_url),0) not between 10 and 2000 or p_url !~ '^https://[^[:space:]]+$' then raise exception 'Invalid payment checkout.'; end if;
 select * into t from public.token_topups where id=p_id and funding_source='gateway' for update;
 if not found then raise exception 'Payment request not found.'; end if;
 if t.gateway_session_id is not null then
  if t.gateway_session_id<>p_session_id or t.checkout_url<>p_url then raise exception 'This payment already has a different checkout.'; end if;
  return to_jsonb(t);
 end if;
 if t.status<>'pending' then raise exception 'This payment is no longer pending.'; end if;
 update public.token_topups set gateway_session_id=p_session_id,checkout_url=p_url where id=p_id returning * into t;
 return to_jsonb(t);
end $$;

-- Call ONLY after signature validation AND verification of a fully captured
-- provider payment. The persisted session binds the payment to its owner/amount.
create or replace function public.global_token_confirm_gateway_topup(
 p_gateway text,p_session_id text,p_payment_id text,p_amount_paise bigint,p_currency text
) returns jsonb language plpgsql security definer set search_path='' as $$
declare t public.token_topups; b bigint;
begin
 if p_gateway is null or p_session_id is null or coalesce(length(p_payment_id),0) not between 1 and 200 or p_amount_paise is null or p_currency is distinct from 'INR' then raise exception 'Invalid captured payment.'; end if;
 select * into t from public.token_topups where gateway=p_gateway and gateway_session_id=p_session_id and funding_source='gateway' for update;
 if not found then raise exception 'This gateway payment has no registered checkout.'; end if;
 if p_amount_paise<>t.amount::bigint*100 then raise exception 'Captured amount does not match the wallet top-up.'; end if;
 if t.status='confirmed' then
  if t.gateway_payment_id is distinct from p_payment_id then raise exception 'This checkout was already credited for another payment. Reconcile with the provider.'; end if;
  return to_jsonb(t);
 end if;
 -- A late captured payment is still credited after a prior failed/expired
 -- notification. Only captured money credits the wallet; late failures cannot
 -- undo a successful payment. No customer action is treated as payment proof.
 update public.token_topups set status='confirmed',gateway_payment_id=p_payment_id,
  payment_reference=p_gateway||':'||p_payment_id,reviewed_by=null,reviewed_at=now()
 where id=t.id returning * into t;
 update public.token_accounts set balance=balance+t.amount,total_added=total_added+t.amount,updated_at=now()
 where user_id=t.user_id returning balance into b;
 if not found then raise exception 'Wallet account is unavailable.'; end if;
 insert into public.token_account_ledger(user_id,reference_id,kind,amount,balance_after) values(t.user_id,t.id,'added',t.amount,b);
 insert into public.token_admin_audit(actor_id,action,subject_id,details)
 values(null,'gateway_topup_confirmed',t.user_id,jsonb_build_object('id',t.id,'gateway',p_gateway,'payment_id',p_payment_id,'amount',t.amount));
 return to_jsonb(t);
end $$;

create or replace function public.global_token_fail_gateway_topup(p_gateway text,p_session_id text,p_status text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare t public.token_topups;
begin
 if p_status is null or p_status not in ('failed','expired') then raise exception 'Invalid payment status.'; end if;
 select * into t from public.token_topups where gateway=p_gateway and gateway_session_id=p_session_id and funding_source='gateway' for update;
 if not found then raise exception 'Payment checkout not found.'; end if;
 if t.status='pending' then update public.token_topups set status=p_status where id=t.id returning * into t; end if;
 return to_jsonb(t);
end $$;

create or replace function public.global_token_abort_gateway_checkout(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
 -- Only a definitive checkout-creation failure, not a lost/ambiguous response.
 update public.token_topups set status='failed' where id=p_id and funding_source='gateway' and gateway_session_id is null and status='pending';
end $$;

create or replace function public.global_token_cancel_topup(p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare u uuid:=public.global_token_actor();
begin
 if exists(select 1 from public.token_topups where id=p_id and user_id=u and funding_source='gateway') then raise exception 'Manage this payment through secure checkout, or check its payment status.'; end if;
 update public.token_topups set status='cancelled' where id=p_id and user_id=u and status='pending' and funding_source='manual';
end $$;

-- Receiver approval stays an admin action. Funding approval is retired.
revoke all on function public.global_token_request_topup(uuid,integer),public.global_token_review_topup(uuid,boolean,text) from public,anon,authenticated;
revoke all on function public.global_token_begin_paid_topup(uuid,uuid,integer,text),public.global_token_attach_checkout(uuid,text,text),public.global_token_confirm_gateway_topup(text,text,text,bigint,text),public.global_token_fail_gateway_topup(text,text,text) from public,anon,authenticated;
grant execute on function public.global_token_begin_paid_topup(uuid,uuid,integer,text),public.global_token_attach_checkout(uuid,text,text),public.global_token_confirm_gateway_topup(text,text,text,bigint,text),public.global_token_fail_gateway_topup(text,text,text) to service_role;
revoke all on function public.global_token_abort_gateway_checkout(uuid) from public,anon,authenticated;
grant execute on function public.global_token_abort_gateway_checkout(uuid) to service_role;

create or replace function public.global_token_admin_data() returns jsonb
language plpgsql security definer set search_path='' as $$
begin
 perform public.global_token_actor();
 if not public.global_token_is_admin() then raise exception 'Token administrator required.' using errcode='42501'; end if;
 return jsonb_build_object('receivers',coalesce((select jsonb_agg(to_jsonb(x)) from (
  select r.*,coalesce(a.balance,0) as balance,coalesce(a.total_received,0) as total_received
  from public.token_receiver_approvals r left join public.token_accounts a using(user_id)
  order by r.updated_at desc limit 500) x),'[]'::jsonb),'topups','[]'::jsonb);
end $$;
notify pgrst,'reload schema';
commit;
