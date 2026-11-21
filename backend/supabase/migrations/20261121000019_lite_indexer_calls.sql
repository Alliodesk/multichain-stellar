-- Signed indexer calls answered once (docs/DESIGN-stellar-parity.md §6.1, §6.15; _shared/cron.ts,
-- lite-indexer/index.ts firstCall). Each call the cron job makes to lite-indexer carries the moment it was signed for, in
-- unix seconds. Before it runs any job, the indexer records that moment here; a call whose moment is recorded already is
-- refused, so a call sent again within its two-minute window never runs the jobs a second time. The indexer deletes
-- moments recorded more than a day ago as it records new ones.
--
-- Purely additive: until this is applied, the indexer accepts each signed call on its window alone, so it can be
-- applied before or after the functions. No begin/commit here: backend/tests/sql/indexer_cron_test.sql applies this file
-- a second time inside its own transaction, which proves every statement can run again.

create table if not exists lite.indexer_calls (
  -- The moment the call was signed for (unix seconds), as x-cron-at carries it.
  at bigint primary key check (at > 0),
  received_at timestamptz not null default now()
);
-- The daily cleanup's range scan.
create index if not exists indexer_calls_received on lite.indexer_calls (received_at);

-- ------------------------------------------------------------------------------------------------ access

-- Closed to everyone but lite_api, as every lite table is (migrations 4, 12 and 17). Granted explicitly, whichever role
-- applies this file: migration 4's default privileges cover only objects its own role creates. DELETE: the indexer
-- removes moments older than a day itself.
revoke all on lite.indexer_calls from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then execute 'revoke all on lite.indexer_calls from anon'; end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then execute 'revoke all on lite.indexer_calls from authenticated'; end if;
end $$;
grant select, insert, update, delete on lite.indexer_calls to lite_api;

-- The RLS-and-policy loop of 20261013000004: RLS on every lite table, and lite_api's one policy on each.
do $$
declare t record;
begin
  for t in select tablename from pg_tables where schemaname = 'lite' loop
    execute format('alter table lite.%I enable row level security', t.tablename);
    execute format('drop policy if exists lite_api_all on lite.%I', t.tablename);
    execute format('create policy lite_api_all on lite.%I for all to lite_api using (true) with check (true)', t.tablename);
  end loop;
end $$;
