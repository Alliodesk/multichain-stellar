-- What DyorHQ sponsors in the database (migrations 20261115000015 and 20261117000016; docs/DESIGN-stellar-native.md
-- §2.3, §2.4): an account's setup ('activate') and, on mainnet, one starter swap ('starter'), each once per address; a
-- daily cap per hashed IP over both; one daily ceiling for everything the sponsor pays; no sponsorship of a step's fee
-- ('fee'); a new tx_log row is the user's; and access: lite_api runs the functions, anon and authenticated don't.
-- One transaction, rolled back.
begin;

-- 1. A step's fee is no longer sponsored: a 'fee' row is refused, so no per-address daily limit is ever reached.
do $$
declare r record;
begin
  execute 'set local role lite_api';
  begin
    select * into r from lite.reserve_sponsorship('G' || repeat('A', 55), 'fee', repeat('0', 64), 100, null, null, null, 100, 0, 3, 10000, 1000000);
    raise exception 'a step''s fee was sponsored: %', r;
  exception when check_violation then null;
  end;
  execute 'reset role';
  if (select count(*) from lite.sponsorships) <> 0 then raise exception 'a refused fee left a row'; end if;
  if to_regclass('lite.sponsorships_address_day') is not null then raise exception 'the fee kind''s index is still there'; end if;
  raise notice 'ok: no sponsored fees';
end $$;

-- 2. A setup and a starter swap: once per address each, with their attempts; one doesn't use the other's.
do $$
declare r record; a constant text := 'G' || repeat('B', 55); ip constant text := repeat('1', 64);
begin
  execute 'set local role lite_api';
  select * into r from lite.reserve_sponsorship(a, 'activate', ip, 100, 3, 10, 1000, 10, 15000000, null, null, null);
  if r.id is null then raise exception 'a setup: %', r.refusal; end if;
  if (select reserves from lite.sponsorships where id = r.id) <> 15000000 then raise exception 'the setup''s reserves are not recorded'; end if;
  select * into r from lite.reserve_sponsorship(a, 'activate', ip, 100, 3, 10, 1000, 10, 0, null, null, null);
  if r.refusal is distinct from 'once' then raise exception 'a second setup: %', r.refusal; end if;
  select * into r from lite.reserve_sponsorship(a, 'starter', ip, 400, 3, 10, 1000, 10, 0, null, null, null);
  if r.id is null then raise exception 'a starter swap after the setup: %', r.refusal; end if;
  select * into r from lite.reserve_sponsorship(a, 'starter', ip, 400, 3, 10, 1000, 10, 0, null, null, null);
  if r.refusal is distinct from 'once' then raise exception 'a second starter swap: %', r.refusal; end if;
  begin
    insert into lite.sponsorships (address, kind, ip_hash, fee_reserved) values (a, 'gift', ip, 1);
    raise exception 'an unknown kind was stored';
  exception when check_violation then null;
  end;
  execute 'reset role';
  delete from lite.sponsorships;
  raise notice 'ok: a setup and a starter swap, once each';
end $$;

-- 3. The daily cap per hashed IP counts setups and starter swaps together; without an IP (the check a plan makes when
--    it is built) it isn't counted.
do $$
declare r record; x constant text := repeat('2', 64);
begin
  execute 'set local role lite_api';
  select * into r from lite.reserve_sponsorship('G' || repeat('C', 55), 'activate', x, 1, 3, 10, 1000, 2, 0, null, null, null);
  if r.id is null then raise exception 'first setup from x: %', r.refusal; end if;
  select * into r from lite.reserve_sponsorship('G' || repeat('D', 55), 'starter', x, 1, 3, 10, 1000, 2, 0, null, null, null);
  if r.id is null then raise exception 'a starter swap from x: %', r.refusal; end if;
  select * into r from lite.reserve_sponsorship('G' || repeat('E', 55), 'activate', x, 1, 3, 10, 1000, 2, 0, null, null, null);
  if r.refusal is distinct from 'ip' then raise exception 'a third sponsorship from x: %', r.refusal; end if;
  if lite.sponsorship_refusal('G' || repeat('E', 55), 'activate', null, 1, 3, 10, 1000, 2, 0, null, null, null) is not null then
    raise exception 'a check without an IP counted one';
  end if;
  execute 'reset role';
  delete from lite.sponsorships;
  raise notice 'ok: IP';
end $$;

-- 4. The sponsor's daily ceiling counts every kind and address, fees and reserves; released rows and yesterday's don't.
do $$
declare r record; ip constant text := repeat('3', 64);
begin
  execute 'set local role lite_api';
  select * into r from lite.reserve_sponsorship('G' || repeat('F', 55), 'activate', ip, 100, 3, 10, 100000, 10, 900, null, null, 2000);
  if r.id is null then raise exception 'a setup of 100 + 900: %', r.refusal; end if;
  select * into r from lite.reserve_sponsorship('G' || repeat('G', 55), 'starter', ip, 700, 3, 10, 100000, 10, 0, null, null, 2000);
  if r.id is null then raise exception '1,000 + 700 of 2,000: %', r.refusal; end if;
  select * into r from lite.reserve_sponsorship('G' || repeat('H', 55), 'starter', ip, 301, 3, 10, 100000, 10, 0, null, null, 2000);
  if r.refusal is distinct from 'ceiling' then raise exception '1,700 + 301 of 2,000: %', r.refusal; end if;
  select * into r from lite.reserve_sponsorship('G' || repeat('H', 55), 'starter', ip, 300, 3, 10, 100000, 10, 0, null, null, 2000);
  if r.id is null then raise exception '1,700 + 300 of 2,000: %', r.refusal; end if;
  update lite.sponsorships set status = 'released' where id = r.id;
  update lite.sponsorships set day = day - 1 where kind = 'activate';
  select * into r from lite.reserve_sponsorship('G' || repeat('I', 55), 'activate', ip, 1300, 3, 10, 100000, 10, 0, null, null, 2000);
  if r.id is null then raise exception '700 + 1,300 of 2,000 after a release and a day: %', r.refusal; end if;
  execute 'reset role';
  delete from lite.sponsorships;
  raise notice 'ok: the sponsor''s daily ceiling';
end $$;

-- 5. A new tx_log row is the user's; anon and authenticated reach neither function.
do $$
declare payer text; r text;
begin
  execute 'set local role lite_api';
  insert into lite.tx_log (hash, inner_hash, address, kind, max_fee, step_kind, section)
  values (repeat('4', 64), repeat('5', 64), 'G' || repeat('J', 55), 'swap', 153400, 'swap_soroswap', 'spot');
  select fee_payer into payer from lite.tx_log where hash = repeat('4', 64);
  if payer <> 'user' then raise exception 'a new row is paid by %, not the user', payer; end if;
  execute 'reset role';
  foreach r in array array['anon', 'authenticated'] loop
    begin
      execute format('set local role %I', r);
      perform lite.reserve_sponsorship('G' || repeat('K', 55), 'activate', repeat('9', 64), 1, 3, 10, 1000, 10, 0, null, null, null);
      raise exception '% could reserve a sponsorship', r;
    exception when insufficient_privilege then null;
    end;
    execute 'reset role';
    begin
      execute format('set local role %I', r);
      perform lite.sponsorship_refusal('G' || repeat('K', 55), 'activate', repeat('9', 64), 1, 3, 10, 1000, 10, 0, null, null, null);
      raise exception '% could check a sponsorship', r;
    exception when insufficient_privilege then null;
    end;
    execute 'reset role';
  end loop;
  raise notice 'ok: tx_log default and access';
end $$;

rollback;
