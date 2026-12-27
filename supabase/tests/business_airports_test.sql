begin;
create extension if not exists pgtap with schema extensions;
select plan(7);

-- The airports private jets use are in the list, with the right time zone.
select results_eq(
  $$select icao, iata, tz from airports where icao in ('LFPB', 'EGLF', 'KVNY', 'LFMD', 'LFPN', 'EGKB', 'KSDL', 'LSGS') order by icao$$,
  $$values ('EGKB'::text, 'BQH'::text, 'Europe/London'::text), ('EGLF', 'FAB', 'Europe/London'),
           ('KSDL', 'SCF', 'America/Phoenix'), ('KVNY', 'VNY', 'America/Los_Angeles'),
           ('LFMD', 'CEQ', 'Europe/Paris'), ('LFPB', 'LBG', 'Europe/Paris'),
           ('LFPN', 'TNF', 'Europe/Paris'), ('LSGS', 'SIR', 'Europe/Zurich')$$,
  'the business airports are listed with their IATA code and time zone');
select is((select city from airports where icao = 'LFPB'), 'Paris', 'Le Bourget is in Paris');
select is((select city from airports where icao = 'KVNY'), 'Van Nuys', 'Van Nuys is found by city');
select cmp_ok((select count(*) from airports), '>=', 5600::bigint, 'the list holds the scheduled airports and the business ones');

-- The first seed is untouched.
select is((select name from airports where icao = 'LFPG'), 'Charles de Gaulle International Airport', 'CDG is as it was');
select is((select count(*) from airports where iata is not null and iata = (select iata from airports where icao = 'LFPG') and icao <> 'LFPG'),
  0::bigint, 'an IATA code held by a scheduled airport is not given again');

-- Every airport has a usable time zone.
select is((select count(*) from airports where icao in ('LFPB', 'EGLF', 'KVNY', 'LFMD', 'LFPN', 'EGKB', 'KSDL', 'LSGS') and tz is null),
  0::bigint, 'the business airports all have a time zone');

select * from finish();
rollback;
