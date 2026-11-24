-- Ravers credits, not INR. All mutations are restricted to the authenticated
-- Edge Function's service role. No tokens are minted from client event data.
begin;

-- Backend-only issuer key storage. Never selectable by app users or included
-- in a wallet response. Deployments may instead use Edge Function secrets.
create table public.token_issuer_keys (
    key_id text primary key check (key_id='primary'),
    private_key text not null,
    public_key text not null,
    created_at timestamptz not null default now()
);
alter table public.token_issuer_keys enable row level security;
revoke all on public.token_issuer_keys from public,anon,authenticated;
grant select,insert on public.token_issuer_keys to service_role;

create table public.token_event_policies (
    event_id text primary key check (length(event_id) between 1 and 500),
    event_name text not null check (length(event_name) between 1 and 200),
    ends_at timestamptz not null,
    received_expires_at timestamptz not null,
    redemption_ends_at timestamptz not null,
    ticket_tokens integer not null default 500 check (ticket_tokens between 0 and 1000000),
    offline_limit integer not null default 500 check (offline_limit between 1 and 1000000),
    enabled boolean not null default true,
    check (received_expires_at >= ends_at and redemption_ends_at > ends_at)
);
create table public.token_receivers (
    user_id uuid primary key references auth.users(id) on delete cascade,
    receiver_id uuid not null unique default gen_random_uuid()
);
create table public.token_devices (
    id uuid primary key,
    user_id uuid not null references auth.users(id) on delete cascade,
    public_key text not null check (length(public_key) between 80 and 300),
    revoked boolean not null default false,
    created_at timestamptz not null default now()
);
create table public.token_wallets (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    event_id text not null references public.token_event_policies(event_id),
    ticket_id uuid unique references public.tickets(id),
    kind text not null check (kind in ('ticket','received')),
    balance integer not null default 0 check (balance between 0 and 1000000000),
    reserved integer not null default 0 check (reserved between 0 and 1000000000 and reserved <= balance),
    expires_at timestamptz not null,
    created_at timestamptz not null default now(),
    check ((kind = 'ticket' and ticket_id is not null) or (kind = 'received' and ticket_id is null))
);
create unique index token_received_wallet on public.token_wallets(user_id,event_id,expires_at) where kind = 'received';
create table public.token_allowances (
    id uuid primary key,
    user_id uuid not null references auth.users(id) on delete cascade,
    device_id uuid not null references public.token_devices(id),
    wallet_id uuid not null references public.token_wallets(id),
    event_id text not null references public.token_event_policies(event_id),
    amount integer not null check (amount between 1 and 1000000),
    spent integer not null default 0 check (spent between 0 and amount),
    expires_at timestamptz not null,
    redeem_until timestamptz not null,
    received_expires_at timestamptz not null,
    closed boolean not null default false,
    created_at timestamptz not null default now(),
    check (redeem_until > expires_at)
);
create table public.token_transfers (
    id uuid primary key,
    sender_id uuid not null references auth.users(id),
    recipient_id uuid not null references auth.users(id),
    wallet_id uuid not null references public.token_wallets(id),
    event_id text not null references public.token_event_policies(event_id),
    allowance_id uuid not null references public.token_allowances(id),
    sequence integer not null check (sequence > 0),
    amount integer not null check (amount between 1 and 1000000),
    status text not null check (status in ('confirmed','rejected')),
    reason text,
    packet jsonb not null,
    created_at timestamptz not null default now(),
    check (sender_id <> recipient_id)
);
create unique index token_settled_sequence on public.token_transfers(allowance_id,sequence) where status = 'confirmed';
create table public.token_ledger (
    id uuid primary key default gen_random_uuid(),
    wallet_id uuid not null references public.token_wallets(id),
    transfer_id uuid references public.token_transfers(id),
    kind text not null check (kind in ('grant','sent','received','expired')),
    amount integer not null,
    created_at timestamptz not null default now()
);
create index token_wallet_owner on public.token_wallets(user_id);
create index token_transfer_participants on public.token_transfers(sender_id,recipient_id,created_at desc);

alter table public.token_event_policies enable row level security;
alter table public.token_receivers enable row level security;
alter table public.token_devices enable row level security;
alter table public.token_wallets enable row level security;
alter table public.token_allowances enable row level security;
alter table public.token_transfers enable row level security;
alter table public.token_ledger enable row level security;
create policy token_policy_read on public.token_event_policies for select to authenticated using (true);
create policy token_receiver_own on public.token_receivers for select to authenticated using (user_id = auth.uid());
create policy token_device_own on public.token_devices for select to authenticated using (user_id = auth.uid());
create policy token_wallet_own on public.token_wallets for select to authenticated using (user_id = auth.uid());
create policy token_allowance_own on public.token_allowances for select to authenticated using (user_id = auth.uid());
create policy token_transfer_own on public.token_transfers for select to authenticated using (sender_id = auth.uid() or recipient_id = auth.uid());
create policy token_ledger_own on public.token_ledger for select to authenticated using (
    exists (select 1 from public.token_wallets w where w.id = wallet_id and w.user_id = auth.uid()));
revoke all on public.token_event_policies, public.token_receivers, public.token_devices,
    public.token_wallets, public.token_allowances, public.token_transfers, public.token_ledger from public,anon,authenticated;
grant select on public.token_event_policies, public.token_receivers, public.token_devices,
    public.token_wallets, public.token_allowances, public.token_transfers, public.token_ledger to authenticated;
grant all on public.token_event_policies, public.token_receivers, public.token_devices,
    public.token_wallets, public.token_allowances, public.token_transfers, public.token_ledger to service_role;

create function public.token_register_device(p_user uuid,p_device uuid,p_public_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.token_devices; r uuid; n text;
begin
    if not exists(select 1 from auth.users where id=p_user and email_confirmed_at is not null and not coalesce(is_anonymous,false)) then
        raise exception 'Verified sign-in required.' using errcode='42501'; end if;
    insert into public.token_receivers(user_id) values(p_user) on conflict do nothing;
    insert into public.token_devices(id,user_id,public_key) values(p_device,p_user,p_public_key) on conflict do nothing;
    select * into d from public.token_devices where id=p_device;
    if d.user_id <> p_user or d.public_key <> p_public_key or d.revoked then
        raise exception 'This wallet device is unavailable.' using errcode='42501'; end if;
    select receiver_id into r from public.token_receivers where user_id=p_user;
    select left(coalesce(nullif(btrim(display_name),''),'Ravers member'),80) into n from public.profiles where id=p_user;
    return jsonb_build_object('user_id',p_user,'receiver_id',r,'device_id',p_device,'public_key',p_public_key,'display_name',coalesce(n,'Ravers member'));
end; $$;

-- Always lock the wallet before any allowance. Never refund an allowance while
-- a recipient can still redeem a signed offline transfer against it.
create function public.token_refresh_wallet(p_wallet uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare w public.token_wallets; a public.token_allowances; remaining integer; expired integer;
begin
    select * into w from public.token_wallets where id=p_wallet for update;
    for a in select * from public.token_allowances where wallet_id=p_wallet and not closed and redeem_until<=now() order by id for update loop
        remaining := a.amount-a.spent;
        update public.token_wallets set reserved=reserved-remaining,
            balance=balance-case when expires_at<=now() then remaining else 0 end where id=p_wallet;
        if w.expires_at<=now() and remaining>0 then
            insert into public.token_ledger(wallet_id,kind,amount) values(p_wallet,'expired',-remaining); end if;
        update public.token_allowances set closed=true where id=a.id;
    end loop;
    select * into w from public.token_wallets where id=p_wallet;
    if w.expires_at<=now() then
        expired := w.balance-w.reserved;
        if expired>0 then
            update public.token_wallets set balance=reserved where id=p_wallet;
            insert into public.token_ledger(wallet_id,kind,amount) values(p_wallet,'expired',-expired);
        end if;
    end if;
end; $$;

create function public.token_snapshot(p_user uuid,p_device uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare t record; wallet_to_refresh uuid;
begin
    if not exists(select 1 from public.token_devices where id=p_device and user_id=p_user and not revoked) then
        raise exception 'Register this device first.' using errcode='42501'; end if;
    -- Grant only configured, server-confirmed tickets, exactly once per ticket.
    for t in select tk.id,tk.event_id,p.ticket_tokens,p.ends_at from public.tickets tk
        join public.token_event_policies p on p.event_id=tk.event_id
        where tk.user_id=p_user and tk.payment_status='paid' and tk.status in ('Confirmed','Used') and p.enabled and p.ends_at>now()
        order by tk.id loop
        wallet_to_refresh:=null;
        insert into public.token_wallets(user_id,event_id,ticket_id,kind,balance,expires_at)
            values(p_user,t.event_id,t.id,'ticket',t.ticket_tokens,t.ends_at)
            on conflict(ticket_id) do nothing returning id into wallet_to_refresh;
        if wallet_to_refresh is not null then insert into public.token_ledger(wallet_id,kind,amount) values(wallet_to_refresh,'grant',t.ticket_tokens); end if;
    end loop;
    for wallet_to_refresh in select id from public.token_wallets where user_id=p_user order by id loop
        perform public.token_refresh_wallet(wallet_to_refresh);
    end loop;
    return jsonb_build_object(
        'wallets',coalesce((select jsonb_agg(to_jsonb(w)||jsonb_build_object('event_name',p.event_name))
            from public.token_wallets w join public.token_event_policies p using(event_id) where w.user_id=p_user),'[]'::jsonb),
        'allowances',coalesce((select jsonb_agg(to_jsonb(a)) from public.token_allowances a
            where a.user_id=p_user and a.device_id=p_device and not a.closed),'[]'::jsonb),
        'transfers',coalesce((select jsonb_agg(to_jsonb(x)) from (select id,sender_id,recipient_id,event_id,amount,status,reason,created_at
            from public.token_transfers where sender_id=p_user or recipient_id=p_user order by created_at desc limit 200) x),'[]'::jsonb)
    );
end; $$;

create function public.token_reserve(p_user uuid,p_device uuid,p_wallet uuid,p_amount integer,p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare w public.token_wallets; a public.token_allowances; p public.token_event_policies;
begin
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_id::text,6));
    select * into a from public.token_allowances where id=p_id;
    if found then
        if a.user_id<>p_user or a.device_id<>p_device or a.wallet_id<>p_wallet or a.amount<>p_amount then
            raise exception 'Allowance request changed.' using errcode='22023'; end if;
        return to_jsonb(a);
    end if;
    if not exists(select 1 from public.token_devices where id=p_device and user_id=p_user and not revoked) then
        raise exception 'Register this device first.' using errcode='42501'; end if;
    perform public.token_refresh_wallet(p_wallet);
    select * into w from public.token_wallets where id=p_wallet for update;
    if not found or w.user_id<>p_user then raise exception 'Wallet unavailable.' using errcode='42501'; end if;
    select * into p from public.token_event_policies where event_id=w.event_id;
    if p_amount is null or p_amount<1 or p_amount>p.offline_limit or not p.enabled or w.expires_at<=now() then
        raise exception 'Check the amount and event expiry.' using errcode='22023'; end if;
    if w.kind='ticket' and not exists(select 1 from public.tickets where id=w.ticket_id and payment_status='paid' and status in ('Confirmed','Used')) then
        raise exception 'The ticket is no longer active.' using errcode='42501'; end if;
    if w.balance-w.reserved<p_amount then raise exception 'Not enough available tokens.' using errcode='22023'; end if;
    insert into public.token_allowances(id,user_id,device_id,wallet_id,event_id,amount,expires_at,redeem_until,received_expires_at)
        values(p_id,p_user,p_device,p_wallet,w.event_id,p_amount,least(w.expires_at,now()+interval '24 hours'),
            case when w.kind='received' then least(w.expires_at+interval '48 hours',now()+interval '72 hours')
                 else least(p.redemption_ends_at,w.expires_at+interval '48 hours',now()+interval '72 hours') end,
            case when w.kind='received' then w.expires_at else p.received_expires_at end)
        returning * into a;
    update public.token_wallets set reserved=reserved+p_amount where id=p_wallet;
    return to_jsonb(a);
end; $$;

-- The Edge Function verifies issuer/device/receipt signatures before calling
-- this service-only function. The database independently enforces accounting.
create function public.token_settle(p_actor uuid,p_packet jsonb,p_transfer jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare id_value uuid:=(p_transfer->>'id')::uuid; a public.token_allowances; w public.token_wallets;
    old public.token_transfers; recipient uuid:=(p_transfer->>'recipient_id')::uuid;
    sender uuid:=(p_transfer->>'sender_id')::uuid; amount_value integer:=(p_transfer->>'amount')::integer;
    seq integer:=(p_transfer->>'sequence')::integer; receiver_wallet uuid; why text; p public.token_event_policies;
begin
    if p_actor is null or sender is null or recipient is null or p_actor not in (sender,recipient) or sender=recipient or amount_value is null or amount_value<1 or seq is null or seq<1 then
        raise exception 'Invalid transfer participants or amount.' using errcode='42501'; end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(id_value::text,7));
    select * into old from public.token_transfers where id=id_value;
    if found then
        if old.sender_id<>sender or old.recipient_id<>recipient or old.packet<>p_packet then
            raise exception 'Transfer ID was reused with different details.' using errcode='22023'; end if;
        return to_jsonb(old)-'packet';
    end if;
    select * into w from public.token_wallets where id=(p_transfer->>'wallet_id')::uuid for update;
    if not found or w.user_id<>sender then raise exception 'Source wallet unavailable.' using errcode='42501'; end if;
    select * into a from public.token_allowances where id=(p_transfer->>'allowance_id')::uuid for update;
    if not found or a.user_id<>sender or a.wallet_id<>w.id or a.device_id::text<>p_transfer->>'sender_device_id'
        or a.event_id<>p_transfer->>'event_id' then raise exception 'Invalid allowance.' using errcode='42501'; end if;
    select * into p from public.token_event_policies where event_id=a.event_id;
    if a.closed or a.redeem_until<=now() then why:='Offline allowance redemption period ended.';
    elsif not p.enabled then why:='This event wallet is disabled.';
    elsif a.received_expires_at<=now() then why:='These received tokens have expired.';
    elsif amount_value>a.amount-a.spent then why:='Offline allowance already spent.';
    elsif exists(select 1 from public.token_transfers where allowance_id=a.id and sequence=seq and status='confirmed') then why:='Duplicate offline sequence.';
    elsif not exists(select 1 from public.token_devices where id=a.device_id and user_id=sender and not revoked)
       or not exists(select 1 from public.token_devices where id=(p_transfer->>'recipient_device_id')::uuid and user_id=recipient and not revoked) then why:='Wallet device was revoked.';
    elsif w.kind='ticket' and not exists(select 1 from public.tickets where id=w.ticket_id and payment_status='paid' and status in ('Confirmed','Used')) then why:='Ticket was cancelled or refunded.';
    end if;
    insert into public.token_transfers(id,sender_id,recipient_id,wallet_id,event_id,allowance_id,sequence,amount,status,reason,packet)
        values(id_value,sender,recipient,w.id,a.event_id,a.id,seq,amount_value,case when why is null then 'confirmed' else 'rejected' end,why,p_packet)
        returning * into old;
    if why is not null then return to_jsonb(old)-'packet'; end if;
    -- This lock prevents two simultaneous incoming transfers creating two wallets.
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(recipient::text||a.event_id||a.received_expires_at::text,8));
    select id into receiver_wallet from public.token_wallets where user_id=recipient and event_id=a.event_id
        and kind='received' and expires_at=a.received_expires_at for update;
    if receiver_wallet is null then
        insert into public.token_wallets(user_id,event_id,kind,expires_at) values(recipient,a.event_id,'received',a.received_expires_at) returning id into receiver_wallet;
    end if;
    update public.token_wallets set balance=balance-amount_value,reserved=reserved-amount_value where id=w.id;
    update public.token_wallets set balance=balance+amount_value where id=receiver_wallet;
    update public.token_allowances set spent=spent+amount_value where id=a.id;
    insert into public.token_ledger(wallet_id,transfer_id,kind,amount)
        values(w.id,id_value,'sent',-amount_value),(receiver_wallet,id_value,'received',amount_value);
    return to_jsonb(old)-'packet';
end; $$;

revoke all on function public.token_register_device(uuid,uuid,text), public.token_refresh_wallet(uuid),
    public.token_snapshot(uuid,uuid), public.token_reserve(uuid,uuid,uuid,integer,uuid),
    public.token_settle(uuid,jsonb,jsonb) from public,anon,authenticated;
grant execute on function public.token_register_device(uuid,uuid,text), public.token_refresh_wallet(uuid),
    public.token_snapshot(uuid,uuid), public.token_reserve(uuid,uuid,uuid,integer,uuid),
    public.token_settle(uuid,jsonb,jsonb) to service_role;
notify pgrst, 'reload schema';
commit;
