-- lite_api keeps only the privileges the functions use (docs/DESIGN-stellar-parity.md §6.15).
--
-- TRUNCATE stays only on the tables the indexer clears after a testnet reset or a new deployment:
-- lite-indexer/jobs/reset.ts INDEXED_TABLES and lite-indexer/v2_events.ts V2_INDEXED_TABLES. DELETE stays on those
-- (TRUNCATE empties them anyway) and on the tables something running as lite_api deletes from: the functions, the
-- testnet-qa e2e (its keeper_skip rows), and lite.take_rates, which runs as its caller and removes old request counts.
-- Every other lite table keeps SELECT, INSERT and UPDATE and loses DELETE and TRUNCATE.
-- backend/tests/unit/lite_api_grants.test.ts keeps the two lists below, with what later migrations grant or revoke, in
-- step with the reset lists and with every delete in the code and in the migrations' functions;
-- backend/tests/sql/lite_api_privileges_test.sql checks the migrated database table by table.
--
-- Migration 04's default privileges gave lite_api DELETE and TRUNCATE on every table created after it. From here on
-- they give SELECT, INSERT and UPDATE only, so a table a later migration adds gets neither DELETE nor TRUNCATE unless
-- that migration grants it; a table added to a reset list, or a new delete in the code, needs that grant.
--
-- lite.candles sets its search_path like every other lite function. Indexes for the indexer's hourly housekeeping
-- (lite-indexer/jobs/housekeeping.ts) and a new challenge's cleanup (_shared/auth.ts createChallenge): sign-in
-- challenges by address, plans and swap quotes by expiry, and transactions by plan, which a deleted plan's `on delete
-- set null` looks up.
--
-- The functions deployed before this migration delete only from tables that keep DELETE, and truncate only the two
-- reset lists, so it can be applied before the functions that ship with it. Every statement can run again, but running
-- it again after a later migration that grants lite_api DELETE or TRUNCATE on a table outside these lists takes that
-- grant back (and gives back one a later migration revoked), so that later migration is then applied again after it. No
-- begin/commit and no CREATE INDEX CONCURRENTLY: the local stack applies every migration in one transaction. No new
-- table, so no RLS loop.

-- ------------------------------------------------------------------------------------------------ table privileges

-- Table by table, from pg_tables, so a database without one of the later tables works too. A REVOKE removes only the
-- grants its own role made (a superuser's count as the owner's): whatever lite_api still holds afterwards that it
-- shouldn't, because another role granted it, is named with its grantor in one warning.
do $$
declare
  truncate_keep constant text[] := array[
    -- lite-indexer/jobs/reset.ts INDEXED_TABLES
    'lite.launch_trades', 'lite.launches', 'lite.pool_swaps', 'lite.creator_claims', 'lite.token_events',
    'lite.token_balances', 'lite.watch_contracts', 'lite.watch_groups', 'lite.indexer_cursors',
    -- lite-indexer/v2_events.ts V2_INDEXED_TABLES
    'lite.v2_events', 'lite.launch_rewards', 'lite.reward_releases', 'lite.locker_positions', 'lite.harvests',
    'lite.refunds', 'lite.creator_owed', 'lite.pool_candidates', 'lite.keeper_alerts', 'lite.watch_v2_contracts',
    'lite.watch_v2_groups'];
  delete_keep constant text[] := truncate_keep || array[
    -- lite-indexer/jobs/ops.ts, purge.ts and housekeeping.ts; _shared/earn.ts, ttl.ts, media.ts and auth.ts
    'lite.job_runs', 'lite.ref_candles', 'lite.earn_snapshots', 'lite.ttl_checks', 'lite.media_uploads',
    'lite.auth_refresh', 'lite.auth_nonces', 'lite.plans', 'lite.swap_quotes',
    -- the testnet-qa e2e removes the keeper_skip rows it added (backend/tests/e2e/lite_e2e_v2.ts)
    'lite.keeper_skip',
    -- lite.take_rates (migration 17) removes old request counts as its caller
    'lite.rate_counts',
    -- lite-indexer/index.ts removes signed calls' moments older than a day (migration 19)
    'lite.indexer_calls'];
  t text;
  left_over text;
begin
  for t in select format('lite.%I', tablename) from pg_tables where schemaname = 'lite' order by tablename loop
    if t = any (truncate_keep) then
      execute format('grant truncate on %s to lite_api', t);
    else
      execute format('revoke truncate on %s from lite_api', t);
    end if;
    if t = any (delete_keep) then
      execute format('grant delete on %s to lite_api', t);
    else
      execute format('revoke delete on %s from lite_api', t);
    end if;
  end loop;

  select string_agg(format('%s %s (granted by %s)', c.oid::regclass, a.privilege_type, pg_get_userbyid(a.grantor)), ', '
                    order by c.relname, a.privilege_type)
    into left_over
    from pg_class c
    cross join lateral aclexplode(c.relacl) a
   where c.relnamespace = 'lite'::regnamespace and c.relkind in ('r', 'p')
     and a.grantee = 'lite_api'::regrole
     and ((a.privilege_type = 'TRUNCATE' and format('lite.%I', c.relname) <> all (truncate_keep))
       or (a.privilege_type = 'DELETE' and format('lite.%I', c.relname) <> all (delete_keep)));
  if left_over is not null then
    raise warning 'lite_api still holds, granted by another role, which alone can revoke it: %', left_over;
  end if;
end $$;

-- ------------------------------------------------------------------------------------------------ default privileges

-- Default privileges belong to the role that set them, and a role changes only its own (or one it is a member of).
-- Each role whose defaults in schema lite give lite_api DELETE or TRUNCATE loses those two; one this role may not
-- change is named in a warning and keeps them. SELECT, INSERT and UPDATE stay in the defaults. Only schema lite and
-- only lite_api.
do $$
declare r text;
begin
  for r in
    select distinct pg_get_userbyid(d.defaclrole)
      from pg_default_acl d
      cross join lateral aclexplode(d.defaclacl) a
     where d.defaclnamespace = 'lite'::regnamespace and d.defaclobjtype = 'r'
       and a.grantee = 'lite_api'::regrole and a.privilege_type in ('DELETE', 'TRUNCATE')
     order by 1
  loop
    begin
      execute format('alter default privileges for role %I in schema lite revoke delete, truncate on tables from lite_api',
                     r);
    exception when insufficient_privilege then
      raise warning 'tables % creates in schema lite still give lite_api DELETE and TRUNCATE: only % or a member of it '
                    'can change that', r, r;
    end;
  end loop;
end $$;
-- The applying role's own defaults, whether or not it set any.
alter default privileges in schema lite revoke delete, truncate on tables from lite_api;

-- ------------------------------------------------------------------------------------------------ lite.candles

-- The only lite function without a fixed search_path. Its body already names lite.launch_trades, so what it answers is
-- the same. Nothing calls it since token_candles replaced it; the guard covers a database where it was dropped.
do $$
begin
  if to_regprocedure('lite.candles(text, text, integer)') is not null then
    alter function lite.candles(text, text, integer) set search_path = lite, pg_temp;
  end if;
end $$;

-- ------------------------------------------------------------------------------------------------ indexes

-- createChallenge deletes the address's unusable challenges before it adds one.
create index if not exists auth_nonces_address on lite.auth_nonces (address);
-- The housekeeping's sweeps: plans a day after they expired, swap quotes an hour after.
create index if not exists plans_expiry on lite.plans (expires_at);
create index if not exists swap_quotes_expiry on lite.swap_quotes (expires_at);
-- A plan is deleted only when none of its transactions is pending, and deleting it sets plan_id null on the rest: both
-- look transactions up by plan. A transaction without a plan is left out: nothing looks it up by plan.
create index if not exists tx_log_plan on lite.tx_log (plan_id) where plan_id is not null;
