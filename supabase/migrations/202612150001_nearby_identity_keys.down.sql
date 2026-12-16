-- Undo 202612150001_nearby_identity_keys.sql. Plain ASCII.
drop function if exists public.nearby_keys(uuid[]);
drop function if exists public.nearby_key_register(text);
drop table if exists social_private.nearby_keys;
