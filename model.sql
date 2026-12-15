-- model.sql : schema + views for the F1 Race Strategy & Tyre Degradation project
-- Run in the Supabase SQL Editor (or: psql "$SUPABASE_DB_URL" -f sql/model.sql)

-- ---------- Tables: Kaggle (historical) ----------
create table if not exists drivers (
  driver_id int primary key,
  code text, forename text, surname text, nationality text
);

create table if not exists races (
  race_id int primary key,
  year int, round int, name text, race_date date
);

create table if not exists results (
  result_id int primary key,
  race_id int references races(race_id),
  driver_id int references drivers(driver_id),
  grid int, position_order int, points numeric
);

-- ---------- Tables: OpenF1 ----------
create table if not exists laps (
  session_key int, driver_number int, lap_number int, lap_duration numeric,
  primary key (session_key, driver_number, lap_number)
);

create table if not exists stints (
  session_key int, driver_number int, stint_number int,
  compound text, lap_start int, lap_end int,
  primary key (session_key, driver_number, stint_number)
);

-- ---------- Bridge tables: connect the two sources ----------
create table if not exists openf1_drivers (
  session_key int, driver_number int, name_acronym text,
  primary key (session_key, driver_number)
);

create table if not exists race_sessions (   -- OpenF1 session -> Kaggle race
  session_key int primary key,
  race_id int references races(race_id)
);

-- ---------- Views ----------
-- 1. OpenF1 driver number -> Kaggle driver id (matched on 3-letter code)
create or replace view driver_map as
select o.session_key, o.driver_number, d.driver_id
from openf1_drivers o
join drivers d on d.code = o.name_acronym;

-- 2. Laps joined to stints, with slow outliers removed
create or replace view clean_laps as
with stint_laps as (
  select l.session_key, l.driver_number, l.lap_number, l.lap_duration,
         s.stint_number, s.compound, s.lap_start, s.lap_end,
         l.lap_number - s.lap_start as tyre_lap,
         exists (select 1 from stints n
                 where n.session_key = s.session_key
                   and n.driver_number = s.driver_number
                   and n.stint_number = s.stint_number + 1) as has_next_stint
  from laps l
  join stints s
    on s.session_key = l.session_key
   and s.driver_number = l.driver_number
   and l.lap_number between s.lap_start and s.lap_end
  where l.lap_duration is not null
),
med as (
  select session_key,
         percentile_cont(0.5) within group (order by lap_duration) as med
  from stint_laps group by session_key
)
select sl.*
from stint_laps sl
join med m using (session_key)
where sl.lap_number > 1
  and not (sl.stint_number > 1 and sl.lap_number = sl.lap_start)
  and not (sl.has_next_stint and sl.lap_number = sl.lap_end)
  and sl.lap_duration < 1.07 * m.med;

-- 3. Question 1: seconds lost per lap of tyre age, by compound
create or replace view v_compound_wear as
select session_key, compound,
       round(regr_slope(lap_duration, tyre_lap)::numeric, 3) as sec_per_lap,
       count(*) as laps_used
from clean_laps
group by session_key, compound;

-- 4. Question 2: drivers who started 10th or lower and finished in the points
create or replace view v_comeback as
select r.year, r.name as race, d.forename || ' ' || d.surname as driver,
       res.grid, res.position_order as finish, res.points,
       res.grid - res.position_order as places_gained
from results res
join drivers d on d.driver_id = res.driver_id
join races r on r.race_id = res.race_id
where res.grid >= 10 and res.points > 0;

-- 5. One row per stint: compound, length, average clean lap time
create or replace view v_stint_summary as
select session_key, driver_number, stint_number, compound,
       count(*) as clean_laps,
       round(avg(lap_duration)::numeric, 3) as avg_lap_s
from clean_laps
group by session_key, driver_number, stint_number, compound;

-- 6. Strategy + result per driver for a mapped race (needs race_sessions + driver_map)
create or replace view v_driver_race_strategy as
select rs.session_key, d.forename || ' ' || d.surname as driver,
       res.grid, res.position_order as finish, res.points,
       count(s.stint_number) as stints,
       count(s.stint_number) - 1 as pit_stops
from race_sessions rs
join results res on res.race_id = rs.race_id
join drivers d on d.driver_id = res.driver_id
join driver_map m on m.driver_id = res.driver_id and m.session_key = rs.session_key
left join stints s on s.session_key = m.session_key and s.driver_number = m.driver_number
group by rs.session_key, d.forename, d.surname, res.grid, res.position_order, res.points;

-- Link the Bahrain 2023 session to its Kaggle race (round 1, 2023)
insert into race_sessions (session_key, race_id)
select 7953, race_id from races where year = 2023 and round = 1
on conflict do nothing;