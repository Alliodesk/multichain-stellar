-- Launch liquidity's positions (migration 20261128000022; docs/DESIGN-launch-liquidity.md §4.6): lite.record_lp_event
-- applies each event to its account's position once. A deposit adds its LP, its √k basis and its amounts; LP leaving
-- takes its share of the basis away; LP arriving by transfer, or more leaving than the indexer saw arrive, leaves the
-- basis unknown; a withdrawal is recorded only. The file runs again; the tables are closed to everyone but lite_api.
-- One transaction, rolled back.
begin;

set local client_min_messages = warning;
\ir ../../supabase/migrations/20261128000022_lite_lp_positions.sql
reset client_min_messages;

do $$
declare
  t constant text := 'CBLPTOKENTESTAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
  pr constant text := 'CBLPPAIRTESTAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
  a constant text := 'GALPACCOUNTAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
  b constant text := 'GBLPACCOUNTBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB';
  p record;
  fresh boolean;
begin
  insert into lite.launches (token, creator, quote, name, symbol, launch_index, supply, phantom, threshold, quote_reserve, token_reserve, created_ledger)
  values (t, a, 'CXLM', 'LP test', 'LPT', 1, 1, 1, 1, 1, 1, 1) on conflict do nothing;

  -- A deposit of 1,000 LP worth 900 in √k units, of 10 tokens and 4 of the quote; recorded once.
  fresh := lite.record_lp_event('e1', t, pr, a, 'deposit', 1000, 10, 4, 110, 44, 900, 'h1', 10, now());
  if not fresh then raise exception 'a new deposit is new'; end if;
  fresh := lite.record_lp_event('e1', t, pr, a, 'deposit', 1000, 10, 4, 110, 44, 900, 'h1', 10, now());
  if fresh then raise exception 'an event applied twice'; end if;
  select * into p from lite.lp_positions where account = a;
  if (p.lp, p.principal_root, p.deposited_token, p.deposited_quote, p.basis_known) is distinct from (1000::numeric, 900::numeric, 10::numeric, 4::numeric, true) then
    raise exception 'after a deposit: %', p;
  end if;

  -- A quarter leaves (the transfer into the pair before a withdrawal): a quarter of the basis goes with it.
  perform lite.record_lp_event('e2:out', t, pr, a, 'transfer_out', 250, null, null, null, null, null, 'h2', 11, now());
  perform lite.record_lp_event('e3', t, pr, a, 'withdraw', 250, 2, 1, 108, 43, null, 'h2', 11, now());
  select * into p from lite.lp_positions where account = a;
  if (p.lp, p.principal_root, p.deposited_token, p.deposited_quote, p.basis_known) is distinct from (750::numeric, 675::numeric, 7::numeric, 3::numeric, true) then
    raise exception 'after a quarter left: %', p;
  end if;
  if (select count(*) from lite.lp_events where account = a) <> 3 then raise exception 'three events recorded'; end if;

  -- LP sent to another account: theirs has no known basis.
  perform lite.record_lp_event('e4:out', t, pr, a, 'transfer_out', 50, null, null, null, null, null, 'h4', 12, now());
  perform lite.record_lp_event('e4:in', t, pr, b, 'transfer_in', 50, null, null, null, null, null, 'h4', 12, now());
  select * into p from lite.lp_positions where account = b;
  if (p.lp, p.basis_known) is distinct from (50::numeric, false) then raise exception 'LP received: %', p; end if;
  -- Its own deposit later keeps the basis unknown: some of the LP came without one.
  perform lite.record_lp_event('e5', t, pr, b, 'deposit', 100, 1, 1, 120, 50, 90, 'h5', 13, now());
  select * into p from lite.lp_positions where account = b;
  if (p.lp, p.basis_known) is distinct from (150::numeric, false) then raise exception 'a deposit after LP received: %', p; end if;

  -- More leaving than the indexer saw arrive: nothing is left, without a basis.
  perform lite.record_lp_event('e6:out', t, pr, b, 'transfer_out', 999, null, null, null, null, null, 'h6', 14, now());
  select * into p from lite.lp_positions where account = b;
  if (p.lp, p.principal_root, p.basis_known) is distinct from (0::numeric, 0::numeric, false) then raise exception 'over-spent: %', p; end if;

  -- Closed to everyone but lite_api.
  if has_table_privilege('public', 'lite.lp_positions', 'select') or has_table_privilege('public', 'lite.lp_events', 'select') then
    raise exception 'PUBLIC reads the positions';
  end if;
  if not has_table_privilege('lite_api', 'lite.lp_positions', 'truncate') or not has_table_privilege('lite_api', 'lite.lp_events', 'truncate') then
    raise exception 'a reset can''t clear the positions';
  end if;
  raise notice 'ok: launch liquidity positions';
end $$;

rollback;
