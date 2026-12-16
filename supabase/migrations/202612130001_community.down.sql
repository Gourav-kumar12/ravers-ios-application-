-- Reverses 202612130001_community.sql. Deletes every community post, group, message, ride and listing.
begin;

do $$
begin
    if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
        begin
            alter publication supabase_realtime drop table
                public.party_social_counts, public.community_posts, public.community_ticket_listings,
                public.community_rides, public.community_ride_requests, public.community_groups,
                public.community_group_messages;
        exception when undefined_object then null;
        end;
    end if;
end;
$$;

drop function if exists public.party_social(text);
drop function if exists public.party_social_list(text[]);
drop function if exists public.party_set_interest(text, text);
drop function if exists public.community_feed(text, text, text, text, timestamptz, integer);
drop function if exists public.community_post(uuid, text, text, text, text, text);
drop function if exists public.community_delete_post(uuid);
drop function if exists public.community_toggle_like(uuid);
drop function if exists public.community_create_crew(text, text, boolean);
drop function if exists public.community_join_group(text, uuid);
drop function if exists public.community_leave_group(uuid);
drop function if exists public.community_crews(text, text);
drop function if exists public.community_my_groups();
drop function if exists public.community_group(uuid);
drop function if exists public.community_group_messages(uuid, timestamptz);
drop function if exists public.community_send(uuid, uuid, text);
drop function if exists public.community_rides(text, text, text[]);
drop function if exists public.community_offer_ride(text, text, text, timestamptz, integer, integer, text);
drop function if exists public.community_request_seat(uuid, text, boolean);
drop function if exists public.community_ride_requests(uuid);
drop function if exists public.community_answer_seat(uuid, uuid, boolean);
drop function if exists public.community_close_ride(uuid, boolean);
drop function if exists public.community_listings(text, text, text);
drop function if exists public.community_list_ticket(text, text, integer, integer, text);
drop function if exists public.community_set_listing(uuid, text);
drop function if exists public.community_contact_seller(uuid);
drop function if exists public.community_leaderboard(text);

drop table if exists public.community_ride_requests;
drop table if exists public.community_rides;
drop table if exists public.community_group_messages;
drop table if exists public.community_group_members;
drop table if exists public.community_groups;
drop table if exists public.community_ticket_listings;
drop table if exists public.community_post_likes;
drop table if exists public.community_posts;
drop table if exists public.party_social_counts;
drop table if exists public.party_interest;

drop schema if exists community_private cascade;

commit;
