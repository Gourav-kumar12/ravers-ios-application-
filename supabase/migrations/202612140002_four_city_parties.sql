-- Four sample city parties (Mumbai, Gurgaon, Delhi, Pune), the old demo parties hidden, and ticket sales
-- repaired for every upcoming published party.
--
-- The apps read public.parties (the 'easy' schema is only read-only views for people in the dashboard).
-- A party is buyable only when it is published AND has an OPEN wallet.events row AND the pass id is one of
-- its passes (wallet_private.party_ticket_problem, else PARTY_UNAVAILABLE); the payment step also needs a
-- wallet.catalog_prices row per pass. wallet_private.party_sync makes both, as party_set_status does.
--
-- Seats left are not stored: public.party_pass_remaining() gives capacity - (paid quantity + pending
-- quantity booked in the last 30 minutes) per pass, and the app shows that; a pass at 0 is sold out.
--
-- Steps
--   1. Insert the 4 parties as published (refused if any of the ids exists already: run once).
--   2. party_sync each one: an OPEN wallet.events row and 3 catalog prices each.
--   3. Old demo parties (ids starting 'evt-'): set to draft when they have no paid tickets; those with paid
--      tickets stay published and are listed in a NOTICE.
--   4. Repair: every published party that has not ended gets party_sync when its wallet.events row is
--      missing or a pass has no catalog price (fixes PARTY_UNAVAILABLE on buy). A party whose events row is
--      CLOSED is only reported (party_sync never reopens a closed event).
--   5. After commit: a read-only list of every party with its wallet event status and catalog price count.
-- Plain ASCII only. Reverse with 202612140002_four_city_parties.down.sql.

begin;

do $$
begin
    if to_regclass('public.parties') is null or to_regclass('public.tickets') is null
       or to_regclass('wallet.events') is null or to_regclass('wallet.catalog_prices') is null then
        raise exception 'Four city parties need public.parties, public.tickets, wallet.events and wallet.catalog_prices';
    end if;
    if to_regprocedure('wallet_private.party_sync(text)') is null then
        raise exception 'Four city parties need wallet_private.party_sync(text): apply the parties migration first';
    end if;
    if exists (select 1 from public.parties p
                where p.id in ('mumbai-party-2026', 'gurgaon-party-2026', 'delhi-party-2026', 'pune-party-2026'))
       or exists (select 1 from wallet.events e
                   where e.event_ref in ('mumbai-party-2026', 'gurgaon-party-2026', 'delhi-party-2026', 'pune-party-2026')) then
        raise exception 'The four city parties already exist (mumbai/gurgaon/delhi/pune-party-2026): this migration has run already, nothing was changed';
    end if;
end;
$$;

-- 1. The parties
insert into public.parties (id, name, venue, city, address, starts_at, ends_at, genres, about, about_title,
                            poster_path, lineup, passes, venue_plan, status, created_at, updated_at)
select v.id, v.name, v.city, v.city, 'Venue address to be confirmed, ' || v.city,
       v.starts_at, v.starts_at + interval '6 hours', '{House}'::text[],
       'Sample listing: venue, artwork and organiser details are still being confirmed.', 'SAMPLE LISTING',
       v.poster, '[]'::jsonb,
       '[{"id": "p1",   "name": "Main Floor - Phase 1", "price": 1000, "capacity": 300,
          "perks": ["General entry, main floor"],   "zone_id": null},
         {"id": "pit",  "name": "Front Pit",            "price": 1500, "capacity": 100,
          "perks": ["Closest to the stage"],        "zone_id": null},
         {"id": "deck", "name": "VIP Deck",             "price": 2000, "capacity": 40,
          "perks": ["Raised deck with private bar"], "zone_id": null}]'::jsonb,
       null, 'published', now(), now()
  from (values
        ('mumbai-party-2026',  'Mumbai Party',  'Mumbai',  timestamptz '2026-12-25 18:00 Asia/Kolkata', 'bundled:party-confetti'),
        ('gurgaon-party-2026', 'Gurgaon Party', 'Gurgaon', timestamptz '2026-12-28 18:00 Asia/Kolkata', 'bundled:party-neon-hands'),
        ('delhi-party-2026',   'Delhi Party',   'Delhi',   timestamptz '2026-12-29 18:00 Asia/Kolkata', 'bundled:party-fairy-lights'),
        ('pune-party-2026',    'Pune Party',    'Pune',    timestamptz '2026-12-30 18:00 Asia/Kolkata', 'bundled:party-confetti')
       ) as v(id, name, city, starts_at, poster);

-- 2. Same checks the party editor runs, then wallet.events + catalog prices
do $$
declare
    r         record;
    v_problem jsonb;
begin
    for r in select p.* from public.parties p
              where p.id in ('mumbai-party-2026', 'gurgaon-party-2026', 'delhi-party-2026', 'pune-party-2026')
              order by p.starts_at
                for update
    loop
        if to_regprocedure('wallet_private.party_problem(jsonb)') is not null then
            execute 'select wallet_private.party_problem($1)' into v_problem using to_jsonb(r);
            if v_problem is not null then
                raise exception 'Party % failed the party checks: %', r.id, v_problem;
            end if;
        end if;
        perform wallet_private.party_sync(r.id);
    end loop;
end;
$$;

-- 3. Hide the old demo parties that never sold a ticket
do $$
declare
    r record;
begin
    for r in select p.id from public.parties p
              where p.id like 'evt-%' and p.status = 'published'
                and exists (select 1 from public.tickets t where t.event_id = p.id and t.payment_status = 'paid')
              order by p.id
    loop
        raise notice 'Kept published (it has paid tickets): %', r.id;
    end loop;
    update public.parties p
       set status = 'draft', updated_at = now()
     where p.id like 'evt-%' and p.status = 'published'
       and not exists (select 1 from public.tickets t where t.event_id = p.id and t.payment_status = 'paid');
end;
$$;

-- 4. Repair ticket sales for every upcoming published party
do $$
declare
    r        record;
    v_status text;
begin
    for r in select p.id, p.passes from public.parties p
              where p.status = 'published' and p.ends_at > now()
              order by p.id
                for update
    loop
        select e.status into v_status from wallet.events e where e.event_ref = r.id;
        if v_status is null
           or exists (select 1 from jsonb_array_elements(r.passes) x
                       where not exists (select 1 from wallet.catalog_prices c
                                          where c.kind = 'pass' and c.ref = r.id || ':' || (x->>'id'))) then
            perform wallet_private.party_sync(r.id);
            if v_status is null then
                raise notice 'Repaired: % had no wallet event, it has an open one now', r.id;
            end if;
            select e.status into v_status from wallet.events e where e.event_ref = r.id;
        end if;
        if v_status is distinct from 'open' then
            raise notice 'Party % is published but its wallet event is % - tickets cannot be bought until it is reopened', r.id, v_status;
        end if;
    end loop;
end;
$$;

commit;

-- 5. Result (read only)
select p.id as party_id,
       p.status as party_status,
       coalesce(e.status, 'none') as wallet_event_status,
       (select count(*) from wallet.catalog_prices c
         where c.kind = 'pass' and left(c.ref, char_length(p.id) + 1) = p.id || ':') as catalog_prices,
       jsonb_array_length(p.passes) as passes,
       p.starts_at
  from public.parties p
  left join wallet.events e on e.event_ref = p.id
 order by p.starts_at, p.id;
