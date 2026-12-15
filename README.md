 # F1 Data Lab

**Live app:** [https://f1appy.streamlit.app/]
**Repository:** [origin  https://github.com/Sara-Sid/blank-app]



An interactive Formula 1 analytics app that combines historical race results with modern tyre and lap-timing data to show how tyre choice, stint length and pit timing decide a race.

---

## 1. What I built

F1 Data Lab is a Streamlit application backed by a PostgreSQL database hosted on Supabase. Every chart and table in the app is produced by a live query against that database.

**Questions it answers**

- **How quickly does each tyre compound wear out?** Seconds of lap time lost per extra lap of tyre age, for Soft, Medium and Hard, per race or across all races.
- **How do drivers come back from a bad grid slot?** Which drivers started deep in the field and still scored points, how many stops they made, which tyre they finished on, and how their late-race pace compared with the rest of the field.
- **Who won what, and when?** Season standings with a podium and points progression, driver career profiles, head-to-head comparisons, and a race explorer showing places gained and lost from the grid.

**What a user can do**

| Page | What you can do |
|---|---|
| Home | See all-time leaders (wins, podiums, poles) and races per season |
| Tyre degradation | Pick a race (or all races), adjust the fuel-burn correction slider, and see wear per compound, lap time vs tyre age, and wear by circuit |
| Comeback drives | Set how far back "a poor grid slot" is, then see places gained, pit strategy as a stint chart, and late pace vs the field |
| Season standings | Pick a season, see the championship table and cumulative points |
| Driver profile | Career totals and points per season for any driver |
| Head to head | Compare any two drivers on career stats and points by season |
| Race explorer | Pick a race, see the result and places gained or lost |

---

## 2. How the data becomes useful information

### Sources

| Source | What it gives | How it arrives |
|---|---|---|
| Ergast-style historical F1 dataset | Drivers, races, results (grid, finishing position, points, car number, fastest-lap rank) | Loaded into Supabase tables `F1 Drivers`, `F1 Races`, `F1 Results` |
| [OpenF1 API](https://api.openf1.org) | Race sessions, tyre stints, and per-lap timing (2023 onward) | `load_openf1.py` (ETL script) into `F1 Stint` and `F1 Laps` |

The two sources use different identifiers and describe the same races in different ways, so they cannot simply be joined.

### Pipeline

```
OpenF1 API ──► load_openf1.py (extract, transform, upsert) ──┐
                                                             ├──► Supabase (PostgreSQL)
Ergast-style tables ─────────────────────────────────────────┘          │
                                                                  SQL views (model.sql)
                                                                        │
                                                                Streamlit app (live queries)
```

**Extract.** `load_openf1.py` pulls race sessions, then the stints and laps for each session from OpenF1, with retries and a pause between calls to respect the rate limit.

**Transform (in the loader).**
- Drops stints missing a key or lap range, and stints with an unknown or missing compound.
- Standardises compound names to upper case (`SOFT`, `MEDIUM`, `HARD`, and so on).
- Treats a missing `tyre_age_at_start` as 0.
- Derives a missing lap time from the sum of its three sector times.
- De-duplicates on the natural keys and keeps only columns that exist in the target tables.

**Load.** Rows are upserted on the natural keys (`session_key, driver_number, stint_number` for stints and `session_key, driver_number, lap_number` for laps). Running the loader again updates existing rows and never duplicates them, so the pipeline can be rerun safely.

**Reconcile the two sources.** This is the core integration work:
1. **Session to race.** OpenF1 identifies a race by `session_key`; the historical data uses `raceId`. Each session is matched to the race in `F1 Races` whose date is within one day of the session's first lap timestamp.
2. **Car number to driver.** OpenF1 identifies drivers by car number; the historical data uses `driverId`. Within each matched race, the car number in the results table links each OpenF1 driver to the historical driver record.
3. **Lap to stint.** Each lap is attached to the stint whose lap range contains it, which gives every lap a compound and a tyre age.

The app prefers SQL views for this work (`v_app_races`, `v_app_results`, `v_app_stints`, `v_app_laps`), defined in `model.sql`. If the views are missing, the app falls back to an equivalent pandas implementation so it still runs.

### Derived information

| Measure | How it is computed |
|---|---|
| **Clean racing laps** | Removes lap 1, in-laps, out-laps, laps with no time, and outliers slower than 1.07x that driver's median lap in the race (safety cars, incidents) |
| **Tyre age** | `tyre_age_at_start + (lap_number - lap_start)` |
| **Fuel-corrected lap time** | `lap_duration + fuel_rate * lap_number`, default 0.03 s per lap, adjustable in the app |
| **Tyre wear** | Linear regression slope of corrected lap time against tyre age, fitted within each stint (minimum 6 laps and 6 distinct ages), then averaged per compound. Also computed in SQL with `regr_slope()` in the view `v_compound_wear` |
| **Places gained** | `grid - finishing position` |
| **Comeback drive** | Started outside the chosen grid position and scored points (view `v_comeback`) |
| **Late pace vs field** | Average lap time on the driver's final stint minus the field's median lap time on the same laps. Negative means faster than the field |

**Data-quality handling.** Placeholder `\N` values from the historical data become nulls; numeric columns are coerced safely; drivers with no results match are skipped and reported; pit-stop laps and the opening lap are excluded so they do not distort tyre wear; paging uses stable ordering so large tables are not skipped or repeated.

### Database model

PostgreSQL on Supabase. [ADD: list your tables, primary keys and foreign keys here, for example:]

- `F1 Drivers(driverId PK, ...)`
- `F1 Races(raceId PK, year, round, name, date, ...)`
- `F1 Results(resultId PK, raceId FK, driverId FK, number, grid, positionOrder, points, ...)`
- `F1 Stint(session_key, driver_number, stint_number PK, compound, lap_start, lap_end, tyre_age_at_start, ...)`
- `F1 Laps(session_key, driver_number, lap_number PK, lap_duration, date_start, ...)`
- [ADD: session-to-race and entry mapping tables, if `model.sql` creates them]

---

## 3. Why I made the key choices

**PostgreSQL / Supabase.** The project is built on relationships (drivers to results to races, and stints to laps), so a relational model with keys and constraints fits it. SQL window functions, `regr_slope()` and views let the database do the analysis. Supabase offers a free hosted tier and an API that the Streamlit app can query directly. [ADD: the four alternatives from your comparison form and one sentence on why each fit less well, for example MongoDB for weaker joins, or Snowflake or BigQuery for being warehouse-oriented and not suited to an app with many small queries.]

**Upsert on natural keys.** The loader can be rerun after a failure or when a new race weekend is added, without duplicating or corrupting data. Natural keys mean no surrogate IDs have to be tracked.

**Date-based session matching.** The two sources share no identifier for a race, but both know the date. A one-day tolerance handles time-zone differences between UTC lap timestamps and the race date.

**Views for integration and derived results.** Putting joins and cleaning in SQL views keeps the logic in one place and keeps the app thin. The pandas fallback keeps the app working when the views have not been created.

**Fuel correction as a slider.** Cars get lighter and faster as fuel burns, which hides tyre wear. A fixed correction is a simplification, so the user can change it and see how sensitive the result is.

**Streamlit and Altair.** Fast to build, native Python, and able to run live queries on each interaction, with a custom theme for the visual polish.

### Setup and rerunning

```bash
pip install -r requirements.txt

# credentials for the app (.streamlit/secrets.toml)
# SUPABASE_URL = "https://<project>.supabase.co"
# SUPABASE_KEY = "<publishable key>"

# load OpenF1 data (secret key stays in the terminal only)
export SUPABASE_SERVICE_KEY="sb_secret_..."
python load_openf1.py 2023 2024 2025     # add --limit 2 for a quick test

# create the SQL views (run once in the Supabase SQL Editor)
#   model.sql

streamlit run  streamlit_app.py
```

If the loader reports a missing unique constraint, it prints the exact `alter table ... add constraint ... unique (...)` statement to run once in the SQL Editor.

---

## 4. Tradeoffs and limitations

- **Coverage.** OpenF1 data starts in 2023, so tyre and comeback analysis covers only those seasons. A race appears in the app only if it exists in both sources and its date matches. [ADD: how many races are loaded.]
- **Heuristic matching.** Session-to-race matching by date is a heuristic. A double-header weekend or a postponed race could in principle mismatch, and drivers whose car number is missing from the results are skipped.
- **Wear estimate is approximate.** The linear fit ignores traffic, track evolution, weather and driver management. The constant fuel correction is a simplification. The 1.07x median filter removes some genuine slow laps along with incidents.
- **Comeback definition.** Requiring points to count as a comeback excludes strong drives that finished just outside the top 10.
- **Alternatives considered.** A warehouse such as BigQuery or Snowflake would suit larger batch analytics but adds cost and latency for an interactive app. A document database would store OpenF1 JSON as is, but would make the cross-source joins harder. Surrogate keys and a fully normalised dimension model (with separate circuit, constructor and entry tables) would be a next step.
- **Performance.** Lap data is large, and results are cached for ten minutes. Moving more of the aggregation into SQL views, with indexes on `(session_key, driver_number, lap_number)`, would reduce the data sent to the app.
