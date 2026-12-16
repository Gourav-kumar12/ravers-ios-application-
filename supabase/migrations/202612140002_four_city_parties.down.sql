-- Reverses 202612140002_four_city_parties.sql.
--   * Removes the four city parties, their catalog prices and their wallet.events rows. Refused while any
--     of them has a booking, a token payment or a vendor (cancel or delete those parties in the app instead).
--   * Publishes again the old demo parties (ids starting 'evt-') that are drafts now.
--   * The ticket-sales repair (wallet.events rows / catalog prices made for upcoming published parties) is
--     kept: it only made those parties buyable as they were meant to be.
begin;

do $$
declare
    c_ids constant text[] := array['mumbai-party-2026', 'gurgaon-party-2026', 'delhi-party-2026', 'pune-party-2026'];
begin
    if exists (select 1 from public.tickets t where t.event_id = any (c_ids)) then
        raise exception 'A city party has bookings: cancel or delete it in the app instead of running this';
    end if;
    if exists (select 1 from wallet.admin_receipts r join wallet.events e on e.eid = r.eid where e.event_ref = any (c_ids))
       or exists (select 1 from wallet.vendors v join wallet.events e on e.eid = v.eid where e.event_ref = any (c_ids)) then
        raise exception 'A city party has token payments or vendors: cancel or delete it in the app instead of running this';
    end if;

    delete from public.parties p where p.id = any (c_ids);
    delete from wallet.catalog_prices c
     where c.kind = 'pass' and split_part(c.ref, ':', 1) = any (c_ids);
    delete from wallet.party_admins pa using wallet.events e where e.eid = pa.eid and e.event_ref = any (c_ids);
    delete from wallet.events e where e.event_ref = any (c_ids);

    update public.parties p set status = 'published', updated_at = now()
     where p.id like 'evt-%' and p.status = 'draft';
end;
$$;

commit;
