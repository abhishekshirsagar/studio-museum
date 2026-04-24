-- Endless Museum: one-time Supabase setup.
-- Run this in the Supabase SQL editor for your project.
--
-- Prerequisite (dashboard):
--   Authentication → Sign In / Providers → turn ON "Allow anonymous sign-ins".
-- The web client calls supabase.auth.signInAnonymously() on load so every
-- browser gets a real JWT with a stable auth.uid(). RLS ties inserts/deletes to
-- that uid, so visitors can only touch their own rows and storage objects.

-- If the old shape exists, drop it — the column name changed (session_id → user_id).
drop table if exists frames cascade;

create table frames (
  id int primary key check (id between 0 and 249),
  user_id uuid not null references auth.users(id) on delete cascade,
  display_name text not null check (char_length(display_name) between 1 and 40),
  image_path text not null,
  claimed_at timestamptz not null default now()
);

alter table frames enable row level security;

drop policy if exists "read all" on frames;
create policy "read all" on frames for select using (true);

-- Only an authenticated caller can claim a frame, and only as themselves.
drop policy if exists "insert own claim" on frames;
create policy "insert own claim" on frames for insert
with check (
  auth.uid() = user_id
  and char_length(display_name) between 1 and 40
  and id between 0 and 249
);

-- ---- Admin role ------------------------------------------------------------
-- `admin_users` is an allow-list: a user row (from auth.users) must appear here
-- to have elevated privileges. Populate it by first creating a user in
-- Auth → Users (Add user → email + password, confirm email), then running:
--   insert into admin_users (user_id, note)
--     select id, 'site admin' from auth.users where email = 'you@example.com';
create table if not exists admin_users (
  user_id uuid primary key references auth.users(id) on delete cascade,
  added_at timestamptz not null default now(),
  note text
);
alter table admin_users enable row level security;
-- No policies = no anon/authenticated access. Only service_role (dashboard, SQL
-- editor) can read/write this table, so clients can't enumerate admins.

-- Helper that policies and RPCs can call cheaply to check admin status.
create or replace function is_admin() returns boolean
language sql security definer stable
set search_path = public
as $$
  select exists(select 1 from admin_users where user_id = auth.uid());
$$;
grant execute on function is_admin() to anon, authenticated;

-- Owners can remove their own frames; admins can remove anyone's.
drop policy if exists "delete own claim" on frames;
drop policy if exists "delete own or admin" on frames;
create policy "delete own or admin" on frames for delete
using (auth.uid() = user_id or is_admin());

-- Stream INSERTs/UPDATEs/DELETEs to subscribed clients.
alter publication supabase_realtime add table frames;

-- Clear-all wipe RPC. Admin-only (no token): RLS via is_admin() enforces access.
drop function if exists admin_clear_museum(text);
drop function if exists admin_clear_museum();
create or replace function admin_clear_museum() returns int
language plpgsql security definer
set search_path = public
as $$
declare n int;
begin
  if not is_admin() then raise exception 'not authorized'; end if;
  -- "where true" satisfies Supabase's protection against unconstrained DELETEs.
  delete from frames where true;
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke all on function admin_clear_museum() from public, anon;
grant execute on function admin_clear_museum() to authenticated;

-- ---- Storage bucket `art` --------------------------------------------------
-- Create it once (or via dashboard):
--   insert into storage.buckets (id, name, public) values ('art', 'art', true)
--     on conflict (id) do nothing;
--
-- Policies to set on the `art` bucket (Storage → Policies → New policy). Pick
-- "For full customization" and paste the WITH CHECK / USING expression below:
--
--   SELECT (public read):
--     USING:       bucket_id = 'art'
--
--   INSERT (upload scoped to caller's own folder):
--     WITH CHECK:  bucket_id = 'art'
--                  and auth.role() = 'authenticated'
--                  and (storage.foldername(name))[1] = auth.uid()::text
--                  and (storage.foldername(name))[2] ~ '^[0-9]+$'
--
--   DELETE (your own uploads OR any upload if you're an admin):
--     USING:       bucket_id = 'art' and (owner = auth.uid() or public.is_admin())
--
--   UPDATE: none
--
-- The client writes objects at  <auth.uid()>/<frame_id>/<uuid>.<ext>  so the
-- foldername checks above restrict each user to their own subtree. The bucket
-- itself should also have a 5 MB file-size limit and image/* MIME filter set
-- in the dashboard (Storage → art → Settings).
--
-- Admin wipe: the web app's #admin panel now handles this when an admin is
-- signed in. If you ever need to wipe directly from SQL:
--     delete from frames;
-- Then empty the bucket from Storage → art → select all → Delete.
