begin;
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
commit;
