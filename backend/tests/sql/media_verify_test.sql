-- Uploads checked against their ticket (migration 20261121000018; docs/DESIGN-stellar-parity.md §6.9, §6.15): the
-- migration applies twice and puts lite-media's bucket settings back (only that bucket; on a stand-in storage.buckets,
-- since CI's plain Postgres has none); anon and authenticated can't call the 8-argument lite.reserve_media_upload,
-- lite_api can; a ticket's state is one of four and starts 'issued'; the address's budget counts stored bytes when they
-- are more than the ticket declared; the bucket-wide limits of tickets and bytes per UTC day hold over every address
-- and record nothing past them; yesterday's tickets don't count; and migration 09's 6-argument signature still issues
-- tickets under the default bucket limits. One transaction, rolled back.
begin;

-- 0. A stand-in storage.buckets (created here, rolled back with the rest) whose lite-media has drifted: private, 50 MiB,
--    and SVG and HTML allowed. Another bucket holds the same. Then the migration runs again on a database that already
--    has it.
do $$
begin
  if to_regclass('storage.buckets') is null then
    create schema if not exists storage;
    create table storage.buckets (
      id text primary key,
      name text not null,
      public boolean not null default false,
      file_size_limit bigint,
      allowed_mime_types text[]
    );
  end if;
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('lite-media', 'lite-media', false, 52428800, array['image/jpeg', 'image/svg+xml', 'text/html']),
         ('avatars', 'avatars', false, 52428800, array['image/svg+xml', 'text/html'])
  on conflict (id) do update set public = excluded.public, file_size_limit = excluded.file_size_limit,
                                 allowed_mime_types = excluded.allowed_mime_types;
end $$;
set local client_min_messages = warning;
\ir ../../supabase/migrations/20261121000018_lite_media_verify.sql
reset client_min_messages;

do $$
begin
  if (select (public, file_size_limit, allowed_mime_types) from storage.buckets where id = 'lite-media')
     is distinct from (true, 26214400::bigint,
                       array['image/jpeg','image/png','image/webp','image/gif','application/json']) then
    raise exception 'lite-media''s settings were not put back: %', (select row(public, file_size_limit, allowed_mime_types) from storage.buckets where id = 'lite-media');
  end if;
  if (select (public, file_size_limit, allowed_mime_types) from storage.buckets where id = 'avatars')
     is distinct from (false, 52428800::bigint, array['image/svg+xml', 'text/html']) then
    raise exception 'another bucket''s settings were changed';
  end if;
  if to_regclass('lite.media_uploads_bucket_day') is null or to_regclass('lite.media_uploads_open') is null then
    raise exception 'an index is missing';
  end if;
  raise notice 'ok: the migration applies again, and lite-media alone is put back';
end $$;

-- 1. Access: anon and authenticated can't call the 8-argument function, nor can PUBLIC; lite_api can call both.
do $$
declare r text;
begin
  foreach r in array array['anon', 'authenticated'] loop
    begin
      execute format('set local role %I', r);
      perform lite.reserve_media_upload('GAAA', 'uploads/x', 'image/png', 1::bigint, 50, 1000::bigint, 1000, 1000::bigint);
      raise exception '% could call the 8-argument lite.reserve_media_upload', r;
    exception when insufficient_privilege then null;
    end;
    execute 'reset role';
  end loop;
  if has_function_privilege('public', 'lite.reserve_media_upload(text, text, text, bigint, int, bigint, int, bigint)', 'execute')
     or has_function_privilege('public', 'lite.reserve_media_upload(text, text, text, bigint, int, bigint)', 'execute') then
    raise exception 'PUBLIC can execute lite.reserve_media_upload';
  end if;
  if not has_function_privilege('lite_api', 'lite.reserve_media_upload(text, text, text, bigint, int, bigint, int, bigint)', 'execute')
     or not has_function_privilege('lite_api', 'lite.reserve_media_upload(text, text, text, bigint, int, bigint)', 'execute') then
    raise exception 'lite_api cannot call lite.reserve_media_upload';
  end if;
  raise notice 'ok: only lite_api calls lite.reserve_media_upload';
end $$;

-- 2. A ticket's state: one of issued, verified, rejected or missing, 'issued' when recorded; a stored size is never
--    negative.
do $$
declare g text := 'GCLJGH5ZEKQ4G5FLKD6Z5667CUAWQZCNZRMDZLSZKARC6GMOTN46BNYH';
begin
  begin
    insert into lite.media_uploads (path, address, content_type, bytes, status) values ('uploads/state-a', g, 'image/png', 1, 'bogus');
    raise exception 'a ticket in an unknown state was stored';
  exception when check_violation then null;
  end;
  begin
    insert into lite.media_uploads (path, address, content_type, bytes, actual_bytes) values ('uploads/state-b', g, 'image/png', 1, -1);
    raise exception 'a negative stored size was stored';
  exception when check_violation then null;
  end;
  insert into lite.media_uploads (path, address, content_type, bytes) values ('uploads/state-c', g, 'image/png', 1);
  if (select (status, actual_bytes, checked_at, deleted_at) from lite.media_uploads where path = 'uploads/state-c')
     is distinct from ('issued'::text, null::bigint, null::timestamptz, null::timestamptz) then
    raise exception 'a new ticket is not issued and unchecked';
  end if;
  delete from lite.media_uploads;
  raise notice 'ok: a ticket''s state';
end $$;

-- 3. The address's budget, as lite_api runs it, counts what was stored: eight rejected uploads that declared 1 byte
--    and stored 25 MiB each fill A's 200 MiB, while B's eight 1-byte tickets with nothing stored leave room.
set local role lite_api;
do $$
declare
  a text := 'GCLJGH5ZEKQ4G5FLKD6Z5667CUAWQZCNZRMDZLSZKARC6GMOTN46BNYH';
  b text := 'GDFIMZHHSBGAIJUCBALCYGEO2GQKDVWJW4C3LFFLLINXU23OPVEXRITR';
  mb bigint := 1024 * 1024;
begin
  insert into lite.media_uploads (path, address, content_type, bytes, actual_bytes, status)
  select format('uploads/%s/r-%s.png', a, i), a, 'image/png', 1, 25 * mb, 'rejected' from generate_series(1, 8) i;
  insert into lite.media_uploads (path, address, content_type, bytes)
  select format('uploads/%s/i-%s.png', b, i), b, 'image/png', 1 from generate_series(1, 8) i;
  if lite.reserve_media_upload(a, format('uploads/%s/9.png', a), 'image/png', 1::bigint, 50, 200 * mb, 1000, 10240 * mb) then
    raise exception 'a ticket past the stored bytes was issued';
  end if;
  if not lite.reserve_media_upload(b, format('uploads/%s/9.png', b), 'image/png', 1::bigint, 50, 200 * mb, 1000, 10240 * mb) then
    raise exception 'a ticket within the budget was refused';
  end if;
  -- A stored size below what was declared counts the declared bytes.
  delete from lite.media_uploads;
  insert into lite.media_uploads (path, address, content_type, bytes, actual_bytes, status)
  select format('uploads/%s/v-%s.png', a, i), a, 'image/png', 25 * mb, 1, 'verified' from generate_series(1, 8) i;
  if lite.reserve_media_upload(a, format('uploads/%s/10.png', a), 'image/png', 1::bigint, 50, 200 * mb, 1000, 10240 * mb) then
    raise exception 'a ticket past the declared bytes was issued';
  end if;
  delete from lite.media_uploads;
  raise notice 'ok: the address''s budget counts stored bytes';
end $$;

-- 4. The bucket's tickets per UTC day, every address together: with room for 3, three addresses get one each, and the
--    fourth is refused and recorded nowhere. Yesterday's tickets don't count.
do $$
declare
  g text[] := array['GCLJGH5ZEKQ4G5FLKD6Z5667CUAWQZCNZRMDZLSZKARC6GMOTN46BNYH', 'GDFIMZHHSBGAIJUCBALCYGEO2GQKDVWJW4C3LFFLLINXU23OPVEXRITR',
                    'GBDWDUE33LK4FO4EPLRXQBEXN6HH2NUXW7XHTNV52OHWOCZBP274RAHC', 'GDABJYDYBMINC3AFSTMUB3LN2E3TCENU6UCCQ6IJLF55V76A7DZJOXHG'];
  mb bigint := 1024 * 1024;
begin
  insert into lite.media_uploads (path, address, content_type, bytes, day)
  select format('uploads/%s/old-%s.png', g[1], i), g[1], 'image/png', 1, (now() at time zone 'utc')::date - 1 from generate_series(1, 5) i;
  for i in 1..3 loop
    if not lite.reserve_media_upload(g[i], format('uploads/%s/1.png', g[i]), 'image/png', 1::bigint, 50, 200 * mb, 3, 10240 * mb) then
      raise exception 'the bucket''s ticket % of 3 was refused', i;
    end if;
  end loop;
  if lite.reserve_media_upload(g[4], format('uploads/%s/1.png', g[4]), 'image/png', 1::bigint, 50, 200 * mb, 3, 10240 * mb) then
    raise exception 'a ticket past the bucket''s count was issued';
  end if;
  if exists (select 1 from lite.media_uploads where address = g[4]) then
    raise exception 'a refused ticket was recorded';
  end if;
  delete from lite.media_uploads;
  raise notice 'ok: the bucket''s tickets per day';
end $$;

-- 5. The bucket's bytes per UTC day, every address together: of 10 MiB, 4 and 4 MiB fit and a third 4 MiB doesn't; a
--    ticket that declared 1 byte and stored 9 MiB uses 9 MiB of it. Yesterday's tickets don't count.
do $$
declare
  a text := 'GCLJGH5ZEKQ4G5FLKD6Z5667CUAWQZCNZRMDZLSZKARC6GMOTN46BNYH';
  b text := 'GDFIMZHHSBGAIJUCBALCYGEO2GQKDVWJW4C3LFFLLINXU23OPVEXRITR';
  c text := 'GBDWDUE33LK4FO4EPLRXQBEXN6HH2NUXW7XHTNV52OHWOCZBP274RAHC';
  mb bigint := 1024 * 1024;
begin
  insert into lite.media_uploads (path, address, content_type, bytes, day)
  values (format('uploads/%s/old.png', c), c, 'image/png', 25 * mb, (now() at time zone 'utc')::date - 1);
  if not lite.reserve_media_upload(a, format('uploads/%s/1.png', a), 'image/png', 4 * mb, 50, 200 * mb, 1000, 10 * mb)
     or not lite.reserve_media_upload(b, format('uploads/%s/1.png', b), 'image/png', 4 * mb, 50, 200 * mb, 1000, 10 * mb) then
    raise exception '8 MiB of the bucket''s 10 MiB were refused';
  end if;
  if lite.reserve_media_upload(c, format('uploads/%s/1.png', c), 'image/png', 4 * mb, 50, 200 * mb, 1000, 10 * mb) then
    raise exception 'a ticket past the bucket''s bytes was issued';
  end if;
  if not lite.reserve_media_upload(c, format('uploads/%s/2.png', c), 'image/png', 2 * mb, 50, 200 * mb, 1000, 10 * mb) then
    raise exception 'the bucket''s last 2 MiB were refused';
  end if;
  delete from lite.media_uploads;
  insert into lite.media_uploads (path, address, content_type, bytes, actual_bytes, status)
  values (format('uploads/%s/big.png', a), a, 'image/png', 1, 9 * mb, 'rejected');
  if lite.reserve_media_upload(b, format('uploads/%s/3.png', b), 'image/png', 2 * mb, 50, 200 * mb, 1000, 10 * mb) then
    raise exception 'the bucket counted the declared byte, not the 9 MiB stored';
  end if;
  if not lite.reserve_media_upload(b, format('uploads/%s/4.png', b), 'image/png', 1 * mb, 50, 200 * mb, 1000, 10 * mb) then
    raise exception 'the bucket''s last 1 MiB was refused';
  end if;
  delete from lite.media_uploads;
  raise notice 'ok: the bucket''s bytes per day';
end $$;

-- 6. Migration 09's 6-argument signature still issues tickets, under the bucket's default limits: 1000 tickets and
--    2 GiB a day.
do $$
declare
  a text := 'GCLJGH5ZEKQ4G5FLKD6Z5667CUAWQZCNZRMDZLSZKARC6GMOTN46BNYH';
  b text := 'GDFIMZHHSBGAIJUCBALCYGEO2GQKDVWJW4C3LFFLLINXU23OPVEXRITR';
  mb bigint := 1024 * 1024;
begin
  if not lite.reserve_media_upload(b, format('uploads/%s/first.png', b), 'image/png', 1, 50, 200 * mb) then
    raise exception 'the 6-argument signature refused a ticket';
  end if;
  if (select status from lite.media_uploads where path = format('uploads/%s/first.png', b)) <> 'issued' then
    raise exception 'the 6-argument signature recorded no issued ticket';
  end if;
  delete from lite.media_uploads;
  insert into lite.media_uploads (path, address, content_type, bytes)
  select format('uploads/%s/%s.png', a, i), a, 'image/png', 1 from generate_series(1, 1000) i;
  if lite.reserve_media_upload(b, format('uploads/%s/1001.png', b), 'image/png', 1, 50, 200 * mb) then
    raise exception 'the 6-argument signature issued the bucket''s 1001st ticket of the day';
  end if;
  delete from lite.media_uploads;
  insert into lite.media_uploads (path, address, content_type, bytes, actual_bytes, status)
  values (format('uploads/%s/huge.png', a), a, 'image/png', 1, 2048 * mb, 'rejected');
  if lite.reserve_media_upload(b, format('uploads/%s/past.png', b), 'image/png', 1, 50, 200 * mb) then
    raise exception 'the 6-argument signature issued a ticket past the bucket''s 2 GiB';
  end if;
  delete from lite.media_uploads;
  raise notice 'ok: the 6-argument signature, under the default bucket limits';
end $$;
reset role;

rollback;
