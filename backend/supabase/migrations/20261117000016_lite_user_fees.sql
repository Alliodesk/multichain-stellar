-- Users pay their own network fees (docs/DESIGN-stellar-native.md §2.4): DyorHQ sponsors an account's setup
-- ('activate': its reserves, and the fee of the setup's own transactions) and, on mainnet, its one starter swap into
-- XLM ('starter'), never another step's fee ('fee', migration 15).
--
-- New rows of kind 'fee' are refused; rows written before stay as history (the constraint is NOT VALID for them, so
-- adding it scans nothing). The per-address daily limits of migration 15 were the 'fee' kind's only: nothing passes
-- p_address_per_day or p_address_cap to lite.sponsorship_refusal any more. They stay in its signature, with their
-- defaults, so the function and its grants are unchanged; the daily ceiling (p_ceiling) still bounds everything the
-- sponsor account pays.
alter table lite.sponsorships drop constraint if exists sponsorships_kind_check;
alter table lite.sponsorships add constraint sponsorships_kind_check check (kind in ('activate', 'starter')) not valid;

-- The 'fee' kind's per-address daily lookups.
drop index if exists lite.sponsorships_address_day;

-- A step's fee is the user's unless DyorHQ pays it: a new tx_log row is the user's, as before migration 15. Every step
-- the API sends names its payer anyway (plans.ts).
alter table lite.tx_log alter column fee_payer set default 'user';
