-- Pre-launch payment hardening (written against the live schema, Nov 2026).
--
-- 1. CRITICAL: signed-in users could INSERT rows straight into public.orders and
--    public.tickets over the REST API with any `total` (e.g. ₹1 for a hoodie).
--    The wallet Edge Function charges orders.total / tickets.total, so a crafted
--    row could be paid for ₹1 and marked paid. The apps only create orders and
--    tickets through place_product_order / book_ticket (SECURITY DEFINER, server
--    prices), so direct inserts are revoked and their policies dropped.
-- 2. CRITICAL: the legacy `order-payment` Edge Function's
--    order_begin_gateway_payment only checked prices when a product had a row in
--    public.token_catalog (which is empty), so it trusted the phone's price.
--    It now uses wallet.catalog_prices, like place_product_order.
-- 3. touch_updated_at had search_path=public; pinned to '' (body is schema-safe).
begin;

-- 1. No direct order/ticket creation by clients.
revoke insert on public.orders, public.tickets from anon, authenticated;
drop policy if exists orders_insert_own_pending on public.orders;
drop policy if exists tickets_insert_own_pending on public.tickets;

-- 2. Server price is mandatory for online payment.
create or replace function public.order_begin_gateway_payment(
    p_user uuid, p_id uuid, p_items jsonb, p_address jsonb, p_from_vault boolean, p_gateway text
) returns public.orders
language plpgsql security definer set search_path = '' as $$
declare
    existing public.orders;
    line jsonb;
    cart public.vault_items;
    qty integer;
    price integer;
    server_price bigint;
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
        if qty not between 1 and 99 then raise exception 'Invalid quantity.'; end if;
        -- The server catalog is authoritative; an unlisted product cannot be sold.
        server_price := null;
        select c.price into server_price from wallet.catalog_prices c
         where c.kind = 'product' and c.ref = line->'product'->>'id';
        if server_price is null then raise exception 'This item is no longer available.'; end if;
        if server_price <> price then raise exception 'Prices changed. Refresh and try checkout again.'; end if;
        if p_from_vault then
            select * into cart from public.vault_items where user_id = p_user and id = line->>'id';
            if not found or cart.quantity <> qty or cart.product <> line->'product'
               or cart.size is distinct from (line->>'size') then
                raise exception 'Your Vault changed. Refresh it and try checkout again.';
            end if;
        end if;
        total_value := total_value + qty::bigint * server_price;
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
revoke all on function public.order_begin_gateway_payment(uuid, uuid, jsonb, jsonb, boolean, text) from public, anon, authenticated;
grant execute on function public.order_begin_gateway_payment(uuid, uuid, jsonb, jsonb, boolean, text) to service_role;

-- 3.
alter function public.touch_updated_at() set search_path = '';

notify pgrst, 'reload schema';
commit;
