-- Fix: get_streets_for_town timed out (57014) for BOSTON.
-- The function does `select distinct street ... where town = $1 order by street
-- limit/offset`. Without an index on (town, street), Postgres reads the whole
-- houses table, then sorts and de-dupes every row for the town on every page,
-- so large towns hit the statement timeout even for a 50-row page.
-- With this index it can read the town's streets straight from the index, in order.
--
-- Uses CONCURRENTLY so the houses table stays writable while the index builds.
-- CONCURRENTLY can't run inside a transaction: in the SQL editor, run this
-- statement by itself.
CREATE INDEX CONCURRENTLY IF NOT EXISTS houses_town_street_idx
  ON public.houses (town, street)
  WHERE street IS NOT NULL;

-- Refresh planner statistics so it picks the new index right away.
ANALYZE public.houses;
