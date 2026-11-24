-- Product orders paid online through Cashfree (UPI / cards / net banking / wallets).
--
-- Flow: app → `order-payment` Edge Function (create) → order row saved as
-- pending + Cashfree order `ro-<order uuid>` → native Cashfree checkout →
-- `cashfree-webhook` (or the `status` poll) confirms → order becomes paid/Confirmed.
--
-- Only the service role (Edge Functions) can call these functions. The app can
-- never mark an order paid itself.
begin;

alter table public.orders drop constraint if exists orders_payment_method_check;
alter table public.orders add constraint orders_payment_method_check
    check (payment_method in ('upi', 'card', 'tokens', 'netbanking', 'wallet', 'online'));

alter table public.orders
    add column if not exists gateway text,
    add column if not exists gateway_order_id text,
    add column if not exists gateway_session_id text,
    add column if not exists gateway_payment_id text,
    add column if not exists paid_at timestamptz;
create unique index if not exists orders_gateway_order_id_key
    on public.orders(gateway_order_id) where gateway_order_id is not null;

-- 1. Save the order as pending before any money moves. Idempotent per id.
create or replace function public.order_begin_gateway_payment(
    p_user uuid, p_id uuid, p_items jsonb, p_address jsonb, p_from_vault boolean, p_gateway text
) returns public.orders
language plpgsql security definer set search_path = '' as $$
declare
    existing public.orders;
    line jsonb;
    cart public.vault_items;
    cat public.token_catalog;
    qty integer;
    price integer;
    total_value bigint := 0;
    saved public.orders;
begin
    if p_user is null or p_id is null or p_from_vault is null or p_gateway is distinct from 'cashfree' then
        raise exception 'Invalid checkout request.';
    end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_user::text || p_id::text, 0));

    select * into existing from public.orders where id = p_id;
    if found then
        if existing.user_id <> p_user then raise exception 'Order request ID was reused.'; end if;
        return existing;
    end if;

    if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 100
       or (select count(distinct value->>'id') from jsonb_array_elements(p_items)) <> jsonb_array_length(p_items) then
        raise exception 'Check the selected order items.';
    end if;
    if p_address is null or jsonb_typeof(p_address) <> 'object' or
       exists (select 1 from unnest(array['name','phone','line','city','pincode']) f
               where length(btrim(coalesce(p_address->>f, ''))) not between 1 and 500) then
        raise exception 'Check the delivery address.';
    end if;

    for line in select value from jsonb_array_elements(p_items) order by value->>'id' loop
        if coalesce(length(line->>'id'), 0) not between 1 and 500
           or coalesce(length(line->'product'->>'id'), 0) = 0
           or coalesce(line->>'quantity', '') !~ '^[0-9]{1,2}$'
           or coalesce(line->'product'->>'price', '') !~ '^[0-9]{1,8}$' then
            raise exception 'Invalid order item.';
        end if;
        qty := (line->>'quantity')::integer;
        price := (line->'product'->>'price')::integer;
        if qty not between 1 and 99 or price not between 1 and 10000000 then
            raise exception 'Invalid quantity or price.';
        end if;
        -- When the product is in the server catalog, its price is authoritative.
        select * into cat from public.token_catalog
            where kind = 'product' and item_id = line->'product'->>'id' and variant_id = '';
        if found then
            if not cat.active then raise exception 'This product is no longer available.'; end if;
            if cat.price <> price then raise exception 'The product price changed. Refresh before paying.'; end if;
            if cat.stock is not null and cat.stock < qty then raise exception 'Insufficient stock.'; end if;
        end if;
        if p_from_vault then
            select * into cart from public.vault_items where user_id = p_user and id = line->>'id';
            if not found or cart.quantity <> qty or cart.product <> line->'product'
               or cart.size is distinct from (line->>'size') then
                raise exception 'Your Vault changed. Refresh it and try checkout again.';
            end if;
        end if;
        total_value := total_value + qty::bigint * price;
    end loop;
    if total_value < 1 or total_value > 1000000 then
        raise exception 'Order total must be between ₹1 and ₹10,00,000 for online payment.';
    end if;

    insert into public.orders(id, user_id, items, shipping_address, total, payment_method,
                              payment_status, status, checkout_source, gateway, gateway_order_id)
    values (p_id, p_user, p_items, p_address, total_value::integer, 'online', 'pending', 'Placed',
            case when p_from_vault then 'vault' else 'direct' end, p_gateway, 'ro-' || p_id::text)
    returning * into saved;
    return saved;
end $$;

-- 2. Remember the Cashfree payment session for retries.
create or replace function public.order_attach_gateway_session(p_id uuid, p_session_id text)
returns public.orders
language plpgsql security definer set search_path = '' as $$
declare saved public.orders;
begin
    if p_session_id is null or length(p_session_id) not between 1 and 2000 then
        raise exception 'Invalid payment session.';
    end if;
    update public.orders set gateway_session_id = p_session_id
     where id = p_id and payment_method = 'online' and payment_status in ('pending', 'failed')
    returning * into saved;
    if not found then select * into saved from public.orders where id = p_id; end if;
    return saved;
end $$;

-- 3. Gateway-verified success (webhook or server-side status poll). Idempotent.
create or replace function public.order_confirm_gateway_payment(
    p_gateway_order_id text, p_payment_id text, p_amount_paise bigint, p_method text
) returns public.orders
language plpgsql security definer set search_path = '' as $$
declare o public.orders; line jsonb;
begin
    select * into o from public.orders where gateway_order_id = p_gateway_order_id for update;
    if not found then raise exception 'Unknown gateway order.'; end if;
    if o.payment_status = 'paid' then return o; end if;
    if o.payment_status not in ('pending', 'failed') or o.status = 'Cancelled' then
        raise exception 'Order can no longer be paid.';
    end if;
    if p_amount_paise is distinct from o.total::bigint * 100 then
        raise exception 'Paid amount does not match the order total.';
    end if;

    for line in select value from jsonb_array_elements(o.items) loop
        update public.token_catalog set stock = greatest(stock - (line->>'quantity')::integer, 0)
         where kind = 'product' and item_id = line->'product'->>'id' and variant_id = '' and stock is not null;
    end loop;

    update public.orders set
        payment_status = 'paid',
        status = 'Confirmed',
        paid_at = now(),
        gateway_payment_id = left(coalesce(p_payment_id, ''), 200),
        payment_method = case when p_method in ('upi', 'card', 'netbanking', 'wallet') then p_method else payment_method end
     where id = o.id
    returning * into o;

    if o.checkout_source = 'vault' then
        delete from public.vault_items
         where user_id = o.user_id and id in (select value->>'id' from jsonb_array_elements(o.items));
    end if;
    return o;
end $$;

-- 4. Gateway says the order can't be paid any more (expired / terminated).
create or replace function public.order_fail_gateway_payment(p_gateway_order_id text)
returns public.orders
language plpgsql security definer set search_path = '' as $$
declare o public.orders;
begin
    update public.orders set payment_status = 'failed'
     where gateway_order_id = p_gateway_order_id and payment_status = 'pending'
    returning * into o;
    if not found then select * into o from public.orders where gateway_order_id = p_gateway_order_id; end if;
    return o;
end $$;

revoke all on function public.order_begin_gateway_payment(uuid, uuid, jsonb, jsonb, boolean, text) from public, anon, authenticated;
revoke all on function public.order_attach_gateway_session(uuid, text) from public, anon, authenticated;
revoke all on function public.order_confirm_gateway_payment(text, text, bigint, text) from public, anon, authenticated;
revoke all on function public.order_fail_gateway_payment(text) from public, anon, authenticated;
grant execute on function public.order_begin_gateway_payment(uuid, uuid, jsonb, jsonb, boolean, text) to service_role;
grant execute on function public.order_attach_gateway_session(uuid, text) to service_role;
grant execute on function public.order_confirm_gateway_payment(text, text, bigint, text) to service_role;
grant execute on function public.order_fail_gateway_payment(text) to service_role;

notify pgrst, 'reload schema';
commit;
