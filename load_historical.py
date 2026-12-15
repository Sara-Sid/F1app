
import os
import pandas as pd
import psycopg2
from psycopg2.extras import execute_values

DATA = "data"
NA = ["\\N"]  # Kaggle writes missing values as \N

drivers = pd.read_csv(f"{DATA}/drivers.csv", na_values=NA)[
    ["driverId", "code", "forename", "surname", "nationality"]]
races = pd.read_csv(f"{DATA}/races.csv", na_values=NA)[
    ["raceId", "year", "round", "name", "date"]]
results = pd.read_csv(f"{DATA}/results.csv", na_values=NA)[
    ["resultId", "raceId", "driverId", "grid", "positionOrder", "points"]]


def clean(df):
    # NaN -> None so Postgres stores NULL; cast numpy types to plain Python
    return [tuple(None if pd.isna(v) else (v.item() if hasattr(v, "item") else v) for v in row)
            for row in df.itertuples(index=False, name=None)]


conn = psycopg2.connect(os.environ["SUPABASE_DB_URL"])
with conn, conn.cursor() as cur:
    execute_values(cur,
        "insert into drivers (driver_id, code, forename, surname, nationality) values %s "
        "on conflict do nothing", clean(drivers))
    execute_values(cur,
        "insert into races (race_id, year, round, name, race_date) values %s "
        "on conflict do nothing", clean(races))
    execute_values(cur,
        "insert into results (result_id, race_id, driver_id, grid, position_order, points) values %s "
        "on conflict do nothing", clean(results))

    for t in ("drivers", "races", "results"):
        cur.execute(f"select count(*) from {t}")
        print(t, cur.fetchone()[0])
conn.close()