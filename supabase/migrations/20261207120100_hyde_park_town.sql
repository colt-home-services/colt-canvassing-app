-- Make Hyde Park selectable as its own town in the canvassing flow.
--
-- Hyde Park is a Boston neighborhood. Its ~17k houses are already in
-- public.houses with town = 'BOSTON' and zip = '02136'. Instead of rewriting
-- that data (which would also drop them from BOSTON), the canvassing RPCs
-- treat the town name 'HYDE PARK' as BOSTON restricted to ZIP 02136.
-- BOSTON itself is unchanged and still includes these houses.
--
-- The street lists use two branches gated on the parameter: the normal one
-- keeps `town = town_name` for the existing (town, street) index, and the
-- Hyde Park one uses literal values so the planner can prove the partial
-- index predicate below even with a generic (parameterized) plan.

-- Partial index so the Hyde Park street list does not scan all ~395k BOSTON
-- rows (measured 4.6s without it vs ~0.1s for the plain BOSTON list). It only
-- holds the ~17k Hyde Park rows, but building it reads the whole houses table
-- once and briefly blocks writes to houses: apply outside canvassing hours.
CREATE INDEX IF NOT EXISTS idx_houses_hyde_park_street
  ON public.houses (street)
  WHERE town = 'BOSTON' AND zip = '02136';

CREATE OR REPLACE FUNCTION public.get_unique_towns()
 RETURNS TABLE(town text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select t.town from (
    select town from public.mv_unique_towns
    union
    select 'HYDE PARK'
  ) t
  order by t.town;
$function$;

CREATE OR REPLACE FUNCTION public.get_streets_for_town(town_name text)
 RETURNS SETOF text
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select distinct street from (
    select street from public.houses
    where town_name <> 'HYDE PARK' and town = town_name and street is not null
    union all
    select street from public.houses
    where town_name = 'HYDE PARK' and town = 'BOSTON' and zip = '02136'
      and street is not null
  ) s
  order by street;
$function$;

CREATE OR REPLACE FUNCTION public.get_streets_for_town(town_name text, page_limit integer DEFAULT 500, page_offset integer DEFAULT 0)
 RETURNS SETOF text
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select distinct street from (
    select street from public.houses
    where town_name <> 'HYDE PARK' and town = town_name and street is not null
    union all
    select street from public.houses
    where town_name = 'HYDE PARK' and town = 'BOSTON' and zip = '02136'
      and street is not null
  ) s
  order by street
  limit page_limit offset page_offset;
$function$;

CREATE OR REPLACE FUNCTION public.get_houses_for_street(town_name text, street_name text)
 RETURNS TABLE(address text, knocked boolean, answered boolean, signed_up boolean)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select
    address,
    knocked,
    answered,
    signed_up
  from public.houses
  where town = case when town_name = 'HYDE PARK' then 'BOSTON' else town_name end
    and (town_name <> 'HYDE PARK' or zip = '02136')
    and street = street_name
  order by address;
$function$;
