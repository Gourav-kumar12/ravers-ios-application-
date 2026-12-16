-- Restrict profile-images bucket to image MIME types only and cap file size at 5 MB.
-- Without this, any authenticated user could upload arbitrary file types (e.g. .exe, .html)
-- which could be served from the public CDN and used for phishing or drive-by downloads.

update storage.buckets
set
  allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp', 'image/heic', 'image/heif'],
  file_size_limit    = 5242880  -- 5 MiB
where id = 'profile-images';
