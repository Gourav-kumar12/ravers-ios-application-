-- Repairs text from 202612130001_community.sql that a clipboard paste turned a middle dot into two odd characters (U+00AC U+2211):
-- the ticket-chat names community_contact_seller creates, existing chat names, and table comments.
-- Uses a plain hyphen so it survives any paste. Safe to run more than once.

begin;

create or replace function public.community_contact_seller(p_listing uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    v_me uuid := community_private.actor();
    v_listing public.community_ticket_listings%rowtype;
    v_party text;
    v_group uuid;
begin
    select * into v_listing from public.community_ticket_listings l where l.id = p_listing;
    if v_listing.id is null or v_listing.status <> 'active' or social_private.blocked_between(v_me, v_listing.seller_id) then
        return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
    end if;
    if v_listing.seller_id = v_me then
        return jsonb_build_object('ok', false, 'code', 'OWN_LISTING');
    end if;
    select g.id into v_group from public.community_groups g
      join public.community_group_members m on m.group_id = g.id and m.user_id = v_me
     where g.kind = 'ticket' and g.listing_id = p_listing limit 1;
    if v_group is not null then
        return jsonb_build_object('ok', true, 'id', v_group);
    end if;
    select pa.name into v_party from public.parties pa where pa.id = v_listing.party_id;
    -- The buyer starts the chat, so it counts against the buyer's rate limit, not the seller's.
    insert into public.community_groups(kind, party_id, owner_id, name, is_open, max_members, listing_id)
        values ('ticket', v_listing.party_id, v_me,
                left(v_listing.tier_name || ' - ' || coalesce(v_party, 'Ticket'), 60), false, 2, p_listing)
        returning id into v_group;
    insert into public.community_group_members(group_id, user_id, role)
        values (v_group, v_me, 'owner'), (v_group, v_listing.seller_id, 'member');
    return jsonb_build_object('ok', true, 'id', v_group);
end;
$$;

update public.community_groups set name = replace(name, U&'\00AC\2211', '-') where strpos(name, U&'\00AC\2211') > 0;

comment on table public.party_interest is 'COMMUNITY - Who marked a party Interested or Going.';
comment on table public.party_social_counts is 'COMMUNITY - Interested / Going totals per party (trigger-maintained, streamable).';
comment on table public.community_posts is 'COMMUNITY - Event discussion, Buzz feed and Lost & Found posts.';
comment on table public.community_groups is 'COMMUNITY - Group chats: party crews, ride groups, ticket buyer + seller.';
comment on table public.community_rides is 'COMMUNITY - Carpools and travel-together offers for a party.';
comment on table public.community_ticket_listings is 'COMMUNITY - Extra tickets listed by ravers (person-to-person).';

commit;
