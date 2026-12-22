"""Fourth init container (Funcom's db-utils image, uid 1000): brings the game
database to this build with Funcom's own updatedb.py, which installs the schema
into an empty one, and gives every map its partition.

The connection is libpq's PG* variables. The owner CloudNativePG creates is
enough: no superuser (local test on PostgreSQL 17.12, 2026-12-22). updatedb.py
only migrates forward; README.md, "Going back", covers undoing one.
"""

import json
import os
import subprocess
import sys

import psycopg2

# One partition covers the whole map, as in Funcom's template.
DEFINITION = {
    "box": {"max_x": 1, "max_y": 1, "min_x": 0, "min_y": 0},
    "type": "box2d_array",
}


def main():
    pg = {key: os.environ[f"PG{key}"] for key in ("HOST", "PORT", "DATABASE", "USER", "PASSWORD")}
    subprocess.run(
        [sys.executable, "updatedb.py", "--unattended", "--local-as-remote", "--no-backup",
         "--host", f"{pg['HOST']}:{pg['PORT']}",
         "--project-database", pg["DATABASE"], "--admin-database", pg["DATABASE"],
         "--project-user", pg["USER"], "--admin-user", pg["USER"],
         "--project-password", pg["PASSWORD"], "--admin-password", pg["PASSWORD"]],
        cwd="/root/PSQL", env=os.environ | {"FUNCOM_POSTGRES_INSTALL": "/usr"}, check=True,
    )

    with open("/run/dune/maps.json") as file:
        maps = json.load(file)
    connection = psycopg2.connect("")
    with connection, connection.cursor() as cursor:
        cursor.execute("set local search_path = dune, public")
        cursor.execute("select map from world_partition where dimension_index = 0")
        known = {row[0] for row in cursor.fetchall()}
        # In the template's order, so that a new world gets Funcom's ids.
        new = [name for name in maps if name not in known]
        for name in new:
            cursor.execute(
                "select add_partition_unique(%s, %s::jsonb, 0)", (name, json.dumps(DEFINITION))
            )
        if new:
            cursor.execute("select update_partition_labels(false)")
    connection.close()
    print(f"database: {len(new)} partitions added, {len(known)} kept")


if __name__ == "__main__":
    main()
