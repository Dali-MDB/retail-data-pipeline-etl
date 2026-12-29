"""Chapter 05: two real sessions show the concurrency problems and how PostgreSQL prevents them.

It works on small tables named staging.tx_demo_*, created for this run and dropped at the end. The
warehouse and its audit tables are never changed. Run it as the database owner after Day 1:

    python 04_database/11_concurrency_demo.py
"""

import sys
import threading
import time
from contextlib import closing
from pathlib import Path

import psycopg2
from psycopg2 import errors
from psycopg2 import extensions as ext

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "05_airflow" / "scripts"))

from pipeline_common import get_pg_connection, project_root, run_transaction  # noqa: E402

RU, RC = ext.ISOLATION_LEVEL_READ_UNCOMMITTED, ext.ISOLATION_LEVEL_READ_COMMITTED
RR, SR = ext.ISOLATION_LEVEL_REPEATABLE_READ, ext.ISOLATION_LEVEL_SERIALIZABLE


class Demo:
    def __init__(self, t1, t2):
        self.t1, self.t2 = t1, t2
        self.checks = 0
        with t1, t1.cursor() as cursor:
            cursor.execute("SELECT pg_backend_pid()")
            self.prefix = f"staging.tx_demo_{cursor.fetchone()[0]}"
            # No DROP here: if a table of this name exists, it is not ours and the script stops.
            cursor.execute(f"CREATE TABLE {self.prefix}_stock (store_key integer PRIMARY KEY, units integer NOT NULL CHECK (units >= 0))")
            cursor.execute(f"CREATE TABLE {self.prefix}_sales AS SELECT sale_id, date_key, revenue FROM dw.fact_sales WHERE date_key = 20250115")

    def cleanup(self):
        for connection in (self.t1, self.t2):
            connection.rollback()
        self.t1.set_session(isolation_level=RC)
        with self.t1, self.t1.cursor() as cursor:
            cursor.execute(f"DROP TABLE {self.prefix}_stock, {self.prefix}_sales")

    def start(self, level):
        """Two stores with 100 units each, and both sessions at the given isolation level."""
        self.t1.set_session(isolation_level=RC)
        with self.t1, self.t1.cursor() as cursor:
            cursor.execute(f"TRUNCATE {self.prefix}_stock")
            cursor.execute(f"INSERT INTO {self.prefix}_stock VALUES (1, 100), (2, 100)")
        for connection in (self.t1, self.t2):
            connection.set_session(isolation_level=level)
        return self.t1.cursor(), self.t2.cursor()

    def units(self, cursor, store=1, suffix=""):
        cursor.execute(f"SELECT units FROM {self.prefix}_stock WHERE store_key = %s {suffix}", (store,))
        return cursor.fetchone()[0]

    def write(self, cursor, store, units):
        cursor.execute(f"UPDATE {self.prefix}_stock SET units = %s WHERE store_key = %s", (units, store))

    def add(self, cursor, store, units):
        cursor.execute(f"UPDATE {self.prefix}_stock SET units = units + %s WHERE store_key = %s", (units, store))

    def expect(self, text, condition):
        if not condition:
            raise AssertionError(f"Unexpected behaviour: {text}")
        self.checks += 1
        print(f"   ok  {text}")

    # ---- the five problems of the lecture

    def lost_update(self):
        print("\n1. Lost update: r1(x) r2(x) w2(x) c2 w1(x) c1. Two sales of 10 and 20 units leave 70 units.")
        c1, c2 = self.start(RC)
        seen1, seen2 = self.units(c1), self.units(c2)
        self.write(c2, 1, seen2 - 20); self.t2.commit()
        self.write(c1, 1, seen1 - 10); self.t1.commit()
        self.expect("READ COMMITTED, value computed in the application: 90 units, the sale of 20 is lost", self.units(c1) == 90)
        self.t1.commit()

        c1, c2 = self.start(RC)
        self.add(c2, 1, -20); self.t2.commit()
        self.add(c1, 1, -10); self.t1.commit()
        self.expect("prevention 1, UPDATE units = units - n: 70 units", self.units(c1) == 70)
        self.t1.commit()

        c1, c2 = self.start(RC)
        seen1 = self.units(c1, suffix="FOR UPDATE")
        try:
            self.units(c2, suffix="FOR UPDATE NOWAIT")
            blocked = False
        except errors.LockNotAvailable as error:
            blocked = error.pgcode == "55P03"
        self.t2.rollback()
        self.write(c1, 1, seen1 - 10); self.t1.commit()
        self.write(c2, 1, self.units(c2, suffix="FOR UPDATE") - 20); self.t2.commit()
        self.expect("prevention 2, SELECT FOR UPDATE: T2 cannot read for update until T1 ends (55P03 with NOWAIT)", blocked)
        self.expect("             then 70 units", self.units(c1) == 70)
        self.t1.commit()

        self.start(RR)
        attempts = []

        def sell(cursor):
            attempts.append(1)
            seen = self.units(cursor)
            if len(attempts) == 1:  # another session sells between our read and our write
                with self.t2, self.t2.cursor() as other:
                    self.add(other, 1, -20)
            self.write(cursor, 1, seen - 10)

        run_transaction(self.t1, sell)
        with self.t1, self.t1.cursor() as cursor:
            self.expect("prevention 3, REPEATABLE READ: SQLSTATE 40001, the whole transaction runs again, 70 units",
                        len(attempts) == 2 and self.units(cursor) == 70)

    def dirty_read(self):
        print("\n2. Dirty read: w2(x) r1(x) a2. T1 would read a value that never existed.")
        c1, c2 = self.start(RU)
        c1.execute("SHOW transaction_isolation")
        level = c1.fetchone()[0]
        self.write(c2, 1, 0)
        seen = self.units(c1)
        self.t2.rollback(); self.t1.commit()
        self.expect(f"'{level}' is accepted, but T1 reads 100, not the uncommitted 0. PostgreSQL never shows dirty data",
                    level == "read uncommitted" and seen == 100)

    def inconsistent_summary(self):
        print("\n3. Inconsistent summary: r1(x) w2(x) w2(y) c2 r1(y). T2 moves 50 units from store 2 to store 1.")
        for level, name, expected in ((RC, "READ COMMITTED", 150), (RR, "REPEATABLE READ", 200)):
            c1, c2 = self.start(level)
            total = self.units(c1, 1)
            self.add(c2, 1, 50); self.add(c2, 2, -50); self.t2.commit()
            total += self.units(c1, 2); self.t1.commit()
            self.expect(f"{name}: T1 adds up {total} units, the real total is 200", total == expected)

    def non_repeatable_read(self):
        print("\n4. Non-repeatable read: r1(x) w2(x) c2 r1(x).")
        for level, name, expected in ((RC, "READ COMMITTED", (100, 80)), (RR, "REPEATABLE READ", (100, 100))):
            c1, c2 = self.start(level)
            first = self.units(c1)
            self.add(c2, 1, -20); self.t2.commit()
            pair = (first, self.units(c1)); self.t1.commit()
            self.expect(f"{name}: T1 reads {pair[0]} then {pair[1]}", pair == expected)

    def phantom_read(self):
        print("\n5. Phantom read: T1 counts the sales of 15 January 2025 twice, T2 inserts one in between.")
        query = f"SELECT count(*) FROM {self.prefix}_sales WHERE date_key = 20250115"
        for number, (level, name, new_rows) in enumerate(((RC, "READ COMMITTED", 1), (RR, "REPEATABLE READ", 0)), start=1):
            c1, c2 = self.start(level)
            c1.execute(query); first = c1.fetchone()[0]
            c2.execute(f"INSERT INTO {self.prefix}_sales VALUES (%s, 20250115, 1)", (-number,)); self.t2.commit()
            c1.execute(query); second = c1.fetchone()[0]; self.t1.commit()
            self.expect(f"{name}: {first} then {second} rows", second - first == new_rows)

    # ---- beyond the five problems

    def write_skew(self):
        print("\n6. Write skew. Rule: the two stores together keep at least 100 units. Each session sells 80.")
        for level, name in ((RR, "REPEATABLE READ"), (SR, "SERIALIZABLE")):
            c1, c2 = self.start(level)
            refused = None
            try:
                for cursor, store in ((c1, 1), (c2, 2)):
                    cursor.execute(f"SELECT sum(units) FROM {self.prefix}_stock")
                    if cursor.fetchone()[0] - 80 >= 100:
                        self.add(cursor, store, -80)
                self.t1.commit(); self.t2.commit()
            except errors.SerializationFailure as error:
                refused = error.pgcode
                self.t1.rollback(); self.t2.rollback()
            self.t1.set_session(isolation_level=RC)
            c1.execute(f"SELECT sum(units) FROM {self.prefix}_stock"); total = c1.fetchone()[0]; self.t1.commit()
            if level == RR:
                self.expect(f"{name}: both commit, {total} units left, the rule is broken", refused is None and total == 40)
            else:
                self.expect(f"{name}: one session is refused (SQLSTATE {refused}), {total} units left", refused == "40001" and total == 120)

    def deadlock(self):
        print("\n7. Deadlock: T1 locks store 1 then wants store 2, T2 locks store 2 then wants store 1.")

        def move(connection, first, second, ready, outcome):
            try:
                with connection, connection.cursor() as cursor:
                    self.add(cursor, first, -10)
                    if ready:
                        ready.wait(timeout=10)
                    self.add(cursor, second, 10)
                outcome.append("committed")
            except errors.DeadlockDetected as error:
                outcome.append(error.pgcode)

        for crossed in (True, False):
            self.start(RC)
            ready = threading.Barrier(2) if crossed else None
            outcome: list[str] = []
            pairs = ((self.t1, 1, 2), (self.t2, 2, 1) if crossed else (self.t2, 1, 2))
            threads = [threading.Thread(target=move, args=(*pair, ready, outcome)) for pair in pairs]
            for thread in threads:
                thread.start()
            for thread in threads:
                thread.join()
            if crossed:
                self.expect("PostgreSQL detects the cycle and cancels one session (SQLSTATE 40P01)",
                            sorted(outcome) == ["40P01", "committed"])
            else:
                self.expect("prevention, both sessions lock store 1 first: no deadlock", outcome == ["committed"] * 2)

    def table_lock_and_mvcc(self):
        print("\n8. Table lock and MVCC: what happens in the warehouse during a load.")
        c1, c2 = self.start(RC)
        c1.execute(f"LOCK TABLE {self.prefix}_stock IN SHARE ROW EXCLUSIVE MODE")
        self.write(c1, 1, 0)
        began = time.perf_counter()
        seen = self.units(c2)
        waited = time.perf_counter() - began
        self.expect("a reader is not blocked and still sees the last committed value (100)", seen == 100 and waited < 1)
        self.t2.commit()
        try:
            c2.execute(f"LOCK TABLE {self.prefix}_stock IN SHARE ROW EXCLUSIVE MODE NOWAIT")
            refused = False
        except errors.LockNotAvailable:
            refused = True
        self.t2.rollback(); self.t1.commit()
        self.expect("a second load has to wait for the lock", refused)
        self.expect("after COMMIT the reader sees 0", self.units(c2) == 0)
        self.t2.commit()

    def savepoint(self):
        print("\n9. SAVEPOINT: undo one failed statement and keep the rest of the transaction.")
        c1, _ = self.start(RC)
        self.write(c1, 1, 60)
        c1.execute("SAVEPOINT before_error")
        try:
            self.write(c1, 2, -5)
        except errors.CheckViolation as error:
            failed = self.t1.info.transaction_status == ext.TRANSACTION_STATUS_INERROR
            c1.execute("ROLLBACK TO SAVEPOINT before_error")
            self.expect(f"the second update fails (SQLSTATE {error.pgcode}); the transaction is in the 'failed' state", failed)
        self.t1.commit()
        self.expect("the first update is committed, the second is not", (self.units(c1, 1), self.units(c1, 2)) == (60, 100))
        self.write(c1, 1, 0); self.t1.rollback()
        self.expect("ROLLBACK without a savepoint undoes the whole transaction", self.units(c1) == 60)
        self.t1.commit()


def main() -> None:
    project_root()  # loads .env
    with closing(get_pg_connection()) as t1, closing(get_pg_connection()) as t2:
        demo = Demo(t1, t2)
        try:
            for part in (demo.lost_update, demo.dirty_read, demo.inconsistent_summary, demo.non_repeatable_read,
                         demo.phantom_read, demo.write_skew, demo.deadlock, demo.table_lock_and_mvcc, demo.savepoint):
                part()
        finally:
            demo.cleanup()
    print(f"\nAll {demo.checks} behaviours verified.")


if __name__ == "__main__":
    try:
        main()
    except (psycopg2.Error, AssertionError) as exc:
        sys.exit(f"ERROR: {exc}")
