-- ============================================================================
-- Musafir / Royal Night Amusement Island  ·  site media setup
-- Adds: billboard image, bike music, overall background music.
-- Does NOT touch your existing "admin list" table or the "videos" bucket.
-- Run once: Supabase Dashboard → SQL Editor → paste → Run. Safe to re-run.
-- Credit: @prxteek.x5
-- ============================================================================

-- 1) Who is an admin? Same rule the website uses: a signed-in user whose email
--    ends with @musafir-cafe.com (username + "@musafir-cafe.com").
--    IMPORTANT: turn OFF public sign-ups in Authentication → Providers → Email
--    ("Allow new users to sign up"), so only users YOU create can ever be admin.
create or replace function public.is_site_admin()
returns boolean
language sql
stable
as $$
  select coalesce(lower(auth.jwt() ->> 'email') like '%@musafir-cafe.com', false)
     and coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) = false;
$$;

-- 2) One table for the three new media kinds.
create table if not exists public.site_media (
  id          uuid primary key default gen_random_uuid(),
  kind        text not null check (kind in ('billboard', 'bike_music', 'bg_music')),
  title       text,
  file_path   text not null,
  url         text not null,
  is_active   boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

-- Only one published item per kind.
create unique index if not exists site_media_one_active_per_kind
  on public.site_media (kind) where is_active;

alter table public.site_media enable row level security;

drop policy if exists "public reads published media" on public.site_media;
create policy "public reads published media"
  on public.site_media for select
  using (is_active = true);

drop policy if exists "admins read all media" on public.site_media;
create policy "admins read all media"
  on public.site_media for select
  to authenticated
  using (public.is_site_admin());

drop policy if exists "admins insert media" on public.site_media;
create policy "admins insert media"
  on public.site_media for insert
  to authenticated
  with check (public.is_site_admin());

drop policy if exists "admins update media" on public.site_media;
create policy "admins update media"
  on public.site_media for update
  to authenticated
  using (public.is_site_admin())
  with check (public.is_site_admin());

drop policy if exists "admins delete media" on public.site_media;
create policy "admins delete media"
  on public.site_media for delete
  to authenticated
  using (public.is_site_admin());

-- 3) Atomic "replace and publish": swaps the live item in one transaction and
--    returns the OLD file path so the admin panel can delete the old file.
create or replace function public.publish_site_media(
  p_kind text, p_title text, p_path text, p_url text
) returns text
language plpgsql
security invoker
as $$
declare
  old_path text;
begin
  if not public.is_site_admin() then
    raise exception 'Not allowed' using errcode = '42501';
  end if;

  select file_path into old_path
    from public.site_media where kind = p_kind and is_active limit 1;

  delete from public.site_media where kind = p_kind and is_active;

  insert into public.site_media (kind, title, file_path, url, is_active)
  values (p_kind, p_title, p_path, p_url, true);

  return old_path;
end;
$$;

grant execute on function public.publish_site_media(text, text, text, text) to authenticated;

-- 4) Storage bucket. Public = visitors can load the files; only admins can write.
--    Folders inside: billboard/  bike-music/  bg-music/
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'site-media', 'site-media', true, 31457280,
  array['image/png','image/jpeg','image/webp','image/gif',
        'audio/mpeg','audio/mp3','audio/mp4','audio/aac','audio/x-m4a',
        'audio/ogg','audio/wav','audio/x-wav','audio/webm']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "admins upload site media" on storage.objects;
create policy "admins upload site media"
  on storage.objects for insert to authenticated
  with check (bucket_id = 'site-media' and public.is_site_admin());

drop policy if exists "admins update site media" on storage.objects;
create policy "admins update site media"
  on storage.objects for update to authenticated
  using (bucket_id = 'site-media' and public.is_site_admin());

drop policy if exists "admins delete site media" on storage.objects;
create policy "admins delete site media"
  on storage.objects for delete to authenticated
  using (bucket_id = 'site-media' and public.is_site_admin());

-- 5) Realtime so the game updates instantly when admin publishes.
do $$
begin
  alter publication supabase_realtime add table public.site_media;
exception when duplicate_object then null;
end $$;
