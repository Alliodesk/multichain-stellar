-- Launch liquidity's positions (docs/DESIGN-launch-liquidity.md §4.6). Soroswap keeps no record of what each LP paid
-- in, so the indexer keeps each account's cost basis in each graduated launch's pair, from the pair's own events
-- (lite-indexer/jobs/watch.ts): a deposit adds its LP, its amounts and its value in √k units; LP leaving an account (a
-- transfer out, including the one into the pair before a withdrawal) takes its share of all three away; LP arriving by
-- transfer has no basis the indexer knows. The API reads fees earned and the comparison with holding from these and the
-- pair's live reserves (_shared/liquidity.ts). The locker's LP, the pair's own and DyorHQ's contracts' are never a
-- position.
--
-- Additive, and applied before the functions that ship with it: until it is, the indexer's first LP event in a pair stops
-- that pair's watch group (lite.record_lp_event is missing), and GET /v1/liquidity/positions and holdings' Earn part
-- fail (docs/DESIGN-stellar-parity.md's migration table). No begin/commit: the local stack applies every migration in
-- one transaction, and every statement can run again.

-- Every LP event of an account in a launch's pair, once (its event id): what the position view lists, and what makes
-- record_lp_event apply each event to the position once.
create table if not exists lite.lp_events (
  event_id text primary key,
  token text not null references lite.launches(token) on delete cascade,
  pair text not null,
  account text not null,
  kind text not null check (kind in ('deposit', 'withdraw', 'transfer_in', 'transfer_out')),
  -- LP units: what a deposit minted, a withdrawal burned, a transfer moved.
  lp numeric not null check (lp >= 0),
  -- A deposit's or a withdrawal's amounts, and the pair's reserves after it, in the launch token and its quote.
  amount_token numeric,
  amount_quote numeric,
  reserve_token numeric,
  reserve_quote numeric,
  tx_hash text,
  ledger int not null,
  ts timestamptz not null
);
create index if not exists lp_events_account on lite.lp_events (account, ts desc);

-- An account's position in a pair: its LP, and its cost basis while the indexer knows it.
create table if not exists lite.lp_positions (
  pair text not null,
  account text not null,
  token text not null references lite.launches(token) on delete cascade,
  lp numeric not null default 0 check (lp >= 0),
  -- The √k value of what was deposited (isqrt(r_token · r_quote) · lp / T at each deposit), less the share of it that
  -- left with LP: fees earned are the position's √k value now above it.
  principal_root numeric not null default 0 check (principal_root >= 0),
  deposited_token numeric not null default 0 check (deposited_token >= 0),
  deposited_quote numeric not null default 0 check (deposited_quote >= 0),
  -- False once LP arrived by transfer (or left beyond what the indexer saw arrive): fees earned and the comparison with
  -- holding aren't known for it.
  basis_known boolean not null default true,
  updated_ledger int not null,
  primary key (pair, account)
);
create index if not exists lp_positions_account on lite.lp_positions (account) where lp > 0;

-- One LP event, applied to its account's position once (lp_events' event id), in one statement. A deposit adds its LP,
-- p_principal (its √k value, which the indexer works out) and its amounts; LP leaving takes its share of the basis away;
-- LP arriving by transfer adds to the LP and marks the basis unknown; a withdrawal is recorded only (its LP left with the
-- transfer into the pair before it). Answers whether the event was new.
create or replace function lite.record_lp_event(p_event_id text, p_token text, p_pair text, p_account text, p_kind text,
  p_lp numeric, p_amount_token numeric, p_amount_quote numeric, p_reserve_token numeric, p_reserve_quote numeric,
  p_principal numeric, p_tx_hash text, p_ledger int, p_ts timestamptz)
returns boolean
language plpgsql
set search_path = lite, pg_temp
as $$
declare
  held numeric;
begin
  insert into lite.lp_events (event_id, token, pair, account, kind, lp, amount_token, amount_quote, reserve_token,
                              reserve_quote, tx_hash, ledger, ts)
  values (p_event_id, p_token, p_pair, p_account, p_kind, p_lp, p_amount_token, p_amount_quote, p_reserve_token,
          p_reserve_quote, p_tx_hash, p_ledger, p_ts)
  on conflict (event_id) do nothing;
  if not found then
    return false;
  end if;
  if p_kind = 'deposit' then
    insert into lite.lp_positions as p (pair, account, token, lp, principal_root, deposited_token, deposited_quote, updated_ledger)
    values (p_pair, p_account, p_token, p_lp, coalesce(p_principal, 0), coalesce(p_amount_token, 0), coalesce(p_amount_quote, 0), p_ledger)
    on conflict (pair, account) do update
      set lp = p.lp + excluded.lp,
          principal_root = p.principal_root + excluded.principal_root,
          deposited_token = p.deposited_token + excluded.deposited_token,
          deposited_quote = p.deposited_quote + excluded.deposited_quote,
          basis_known = p.basis_known and p_principal is not null,
          updated_ledger = greatest(p.updated_ledger, excluded.updated_ledger);
  elsif p_kind = 'transfer_in' then
    insert into lite.lp_positions as p (pair, account, token, lp, basis_known, updated_ledger)
    values (p_pair, p_account, p_token, p_lp, false, p_ledger)
    on conflict (pair, account) do update
      set lp = p.lp + excluded.lp, basis_known = false, updated_ledger = greatest(p.updated_ledger, excluded.updated_ledger);
  elsif p_kind = 'transfer_out' then
    select lp into held from lite.lp_positions where pair = p_pair and account = p_account for update;
    if held is null or held < p_lp then
      -- More left than the indexer saw arrive: what is left has no known basis.
      insert into lite.lp_positions as p (pair, account, token, lp, basis_known, updated_ledger)
      values (p_pair, p_account, p_token, 0, false, p_ledger)
      on conflict (pair, account) do update
        set lp = 0, principal_root = 0, deposited_token = 0, deposited_quote = 0, basis_known = false,
            updated_ledger = greatest(p.updated_ledger, excluded.updated_ledger);
    elsif held > 0 then
      update lite.lp_positions
         set principal_root = trunc(principal_root * (held - p_lp) / held),
             deposited_token = trunc(deposited_token * (held - p_lp) / held),
             deposited_quote = trunc(deposited_quote * (held - p_lp) / held),
             lp = held - p_lp,
             updated_ledger = greatest(updated_ledger, p_ledger)
       where pair = p_pair and account = p_account;
    end if;
  end if;
  return true;
end
$$;

-- ------------------------------------------------------------------------------------------------ access

-- Closed to everyone but lite_api, as every lite table is (migrations 4, 12 and 17), granted explicitly whichever role
-- applies this file. DELETE and TRUNCATE: both tables are in lite-indexer/jobs/reset.ts INDEXED_TABLES, which a testnet
-- reset or a new deployment clears (migration 21's rule; backend/tests/unit/lite_api_grants.test.ts).
revoke all on lite.lp_events, lite.lp_positions from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then execute 'revoke all on lite.lp_events, lite.lp_positions from anon'; end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then execute 'revoke all on lite.lp_events, lite.lp_positions from authenticated'; end if;
end $$;
grant select, insert, update, delete, truncate on lite.lp_events, lite.lp_positions to lite_api;
revoke all on function lite.record_lp_event(text, text, text, text, text, numeric, numeric, numeric, numeric, numeric, numeric, text, int, timestamptz) from public;
grant execute on function lite.record_lp_event(text, text, text, text, text, numeric, numeric, numeric, numeric, numeric, numeric, text, int, timestamptz) to lite_api;

-- RLS and lite_api's one policy, as 20261013000004's loop gives every lite table, on this file's new tables only.
alter table lite.lp_events enable row level security;
drop policy if exists lite_api_all on lite.lp_events;
create policy lite_api_all on lite.lp_events for all to lite_api using (true) with check (true);
alter table lite.lp_positions enable row level security;
drop policy if exists lite_api_all on lite.lp_positions;
create policy lite_api_all on lite.lp_positions for all to lite_api using (true) with check (true);
