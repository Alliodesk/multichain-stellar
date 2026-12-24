-- The settle job's open sponsorships (lite-indexer/jobs/settle.ts settleSponsorships; docs/DESIGN-stellar-parity.md
-- §4.3): the ones still only reserved a quarter of an hour after they were made, or sent with no logged transaction, and
-- which of them it looks at. The statement is the job's as it sends it (backend/tests/unit/settle_sponsorships.test.ts
-- checks that), its parameter written as its value, run as lite_api with the grants it holds; then what closing one
-- frees: a released setup may be tried again, one that landed counts as the address's one. One transaction, rolled
-- back; now() is the transaction's start throughout.
begin;

do $$
declare
  a constant text := 'G' || repeat('S', 55);
  -- One address per case below, told apart by its last letter; hashes as the columns want them.
  g constant text := 'G' || repeat('T', 54);
  ip constant text := repeat('a', 64);
  hash constant text := repeat('c', 64);
  logged constant text := repeat('d', 64);
  found text[];
  r record;
begin
  execute 'set local role lite_api';
  insert into lite.tx_log (hash, inner_hash, address, kind, max_fee) values (logged, logged, g || 'I', 'activate', 100);
  insert into lite.sponsorships (address, kind, ip_hash, fee_reserved, status, tx_hash, created_at) values
    (g || 'A', 'activate', ip, 100, 'reserved', null, now() - interval '20 minutes'),
    (g || 'B', 'activate', ip, 100, 'reserved', hash, now() - interval '30 minutes'),
    (g || 'C', 'starter', ip, 100, 'reserved', null, now() - interval '9 days'),
    -- Not looked at: its transaction may still land.
    (g || 'D', 'activate', ip, 100, 'reserved', hash, now() - interval '14 minutes'),
    -- Nor this one: RPC may have forgotten its transaction, and "not found" would prove nothing.
    (g || 'E', 'activate', ip, 100, 'reserved', hash, now() - interval '7 hours'),
    -- Sent: only when no logged transaction will settle it.
    (g || 'F', 'activate', ip, 100, 'sent', hash, now() - interval '1 hour'),
    (g || 'I', 'activate', ip, 100, 'sent', logged, now() - interval '1 hour'),
    (g || 'J', 'activate', ip, 100, 'sent', hash, now() - interval '14 minutes'),
    (g || 'K', 'activate', ip, 100, 'sent', hash, now() - interval '7 hours'),
    -- Nor what is closed.
    (g || 'G', 'activate', ip, 100, 'released', null, now() - interval '1 hour'),
    (g || 'H', 'activate', ip, 100, 'success', hash, now() - interval '1 hour');
  with picked as (
    select id, status, tx_hash from lite.sponsorships s
     where created_at < now() - make_interval(secs => 900)
       and (status = 'reserved' or status = 'sent' and not exists (select 1 from lite.tx_log t where t.hash = s.tx_hash))
       and (tx_hash is null or created_at > now() - interval '6 hours')
     order by created_at limit 20
  )
  select array_agg(right(s.address, 1) order by s.created_at) into found from picked join lite.sponsorships s using (id);
  if found is distinct from array['C', 'F', 'B', 'A'] then raise exception 'sponsorships looked at: %', found; end if;

  -- An open reservation keeps its address from being set up; released, it may be tried again, an attempt used; and one
  -- whose transaction landed is the address's one.
  insert into lite.sponsorships (address, kind, ip_hash, fee_reserved, created_at) values (a, 'activate', repeat('b', 64), 100, now() - interval '20 minutes');
  if lite.sponsorship_refusal(a, 'activate', repeat('b', 64), 100, 3, 10, 1000, 10) is distinct from 'once' then raise exception 'an open reservation is not counted'; end if;
  update lite.sponsorships set status = 'released', updated_at = now() where address = a and status = 'reserved';
  select * into r from lite.reserve_sponsorship(a, 'activate', repeat('b', 64), 100, 3, 10, 1000, 10);
  if r.id is null then raise exception 'setup after a release: %', r.refusal; end if;
  update lite.sponsorships set tx_hash = hash, updated_at = now() where id = r.id and status = 'reserved';
  update lite.sponsorships set status = 'sent', tx_hash = hash, updated_at = now() where id = r.id and status = 'reserved';
  update lite.sponsorships set status = 'success', fee_charged = 400, updated_at = now() where id = r.id and status = 'sent';
  if (select status || ' ' || fee_charged from lite.sponsorships where id = r.id) is distinct from 'success 400' then raise exception 'a landed reservation is not settled'; end if;
  if lite.sponsorship_refusal(a, 'activate', repeat('b', 64), 100, 3, 10, 1000, 10) is distinct from 'once' then raise exception 'a landed setup is not counted'; end if;
  execute 'reset role';
  raise notice 'ok: sponsorships left open past a quarter of an hour, and what closing one frees';
end $$;

rollback;
