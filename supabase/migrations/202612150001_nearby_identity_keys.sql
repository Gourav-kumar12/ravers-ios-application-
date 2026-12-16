-- Nearby Partner identity keys.
--
-- Phones that meet over Wi-Fi / Bluetooth (no internet) say who they are with a "hello" card. Without
-- proof, a phone could claim to be someone else's match and write into that chat. Each phone now holds a
-- P-256 signing key (private part never leaves the phone) and registers the public part here while online.
-- Phones download the keys of people they have met, and offline they accept a hello, like or message only
-- when it is signed by one of the claimed account's registered keys.
--
-- * Keys live in social_private (not exposed over the API); access is only through the two functions.
-- * At most 3 keys per account (one per phone); registering a 4th drops the oldest.
-- * Public keys are not secret. Registering someone else's public key under your own account gives you
--   nothing: you still can't sign as them, and it only lets them be recognised as you.
-- * Callers must be signed-in adults (same rule as Partner). Keys of people blocked either way are hidden.
-- Plain ASCII on purpose, so a clipboard paste can't garble it.

create table if not exists social_private.nearby_keys (
    user_id    uuid not null references auth.users(id) on delete cascade,
    -- 65-byte uncompressed P-256 point (0x04 || X || Y), standard base64: 88 chars, starts with "B".
    public_key text not null check (public_key ~ '^B[A-Za-z0-9+/]{86}=$'),
    created_at timestamptz not null default now(),
    primary key (user_id, public_key)
);

alter table social_private.nearby_keys enable row level security;
revoke all on social_private.nearby_keys from public, anon, authenticated;

-- Register (or refresh) this phone's public key for the signed-in account.
create or replace function public.nearby_key_register(p_public_key text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_me uuid := (select auth.uid());
begin
    if v_me is null or not social_private.is_adult(v_me) then
        raise exception 'Not allowed' using errcode = '42501';
    end if;
    if p_public_key is null or p_public_key !~ '^B[A-Za-z0-9+/]{86}=$' then
        raise exception 'Bad key' using errcode = '22023';
    end if;
    insert into social_private.nearby_keys (user_id, public_key)
    values (v_me, p_public_key)
    on conflict (user_id, public_key) do update set created_at = now();
    -- Keep the newest 3 phones.
    delete from social_private.nearby_keys k
     where k.user_id = v_me
       and k.public_key not in (select k2.public_key from social_private.nearby_keys k2
                                 where k2.user_id = v_me
                                 order by k2.created_at desc, k2.public_key
                                 limit 3);
end;
$$;

-- Public keys for up to 100 accounts (people met nearby or matched). Blocked people and the caller's
-- own id are left out.
create or replace function public.nearby_keys(p_users uuid[])
returns table (user_id uuid, public_key text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_me uuid := (select auth.uid());
begin
    if v_me is null or not social_private.is_adult(v_me) then
        raise exception 'Not allowed' using errcode = '42501';
    end if;
    if p_users is null or cardinality(p_users) > 100 then
        raise exception 'Too many' using errcode = '22023';
    end if;
    return query
        select k.user_id, k.public_key
          from social_private.nearby_keys k
         where k.user_id = any (p_users)
           and k.user_id <> v_me
           and not social_private.blocked_between(v_me, k.user_id)
         order by k.user_id, k.created_at desc;
end;
$$;

revoke all on function public.nearby_key_register(text) from public, anon;
revoke all on function public.nearby_keys(uuid[]) from public, anon;
grant execute on function public.nearby_key_register(text) to authenticated;
grant execute on function public.nearby_keys(uuid[]) to authenticated;
