# Transactions, concurrency and recovery (Chapter 05)

Each section says who does the work:

- **Project**: written in this repository.
- **PostgreSQL**: done by the server without our code.
- **Demonstrated**: shown with two real sessions by [`11_concurrency_demo.py`](11_concurrency_demo.py), with assertions.
- **Theory**: explained for the course, not used as such by PostgreSQL.

## 1. Transactions

A transaction is a group of operations that succeeds or fails as a whole.

| Property | Example in the project | Who |
|---|---|---|
| Atomicity | `dw.load_staged_batch` changes dimensions, sales, quarantine and log, or nothing | PostgreSQL, with the boundaries chosen by the project |
| Consistency | Keys, foreign keys, exact `CHECK` constraints on the amounts | Constraints written by the project, enforced by PostgreSQL |
| Isolation | A dashboard query never sees half a load | PostgreSQL (MVCC) |
| Durability | A committed batch survives a crash | PostgreSQL (WAL) |

**States (theory):** active → partially committed → committed; or active → failed → aborted. In PostgreSQL, a session whose statement failed stays in the *failed* state: every command is refused until `ROLLBACK`, or until `ROLLBACK TO SAVEPOINT` returns to a healthy point. Demo 11, case 9 shows it.

`ROLLBACK` undoes the whole transaction. `ROLLBACK TO SAVEPOINT` undoes only what follows the savepoint, and the transaction goes on. In PL/pgSQL, a block with `EXCEPTION` uses a savepoint internally.

## 2. Schedules

Notation: `r1(x)` T1 reads x, `w1(x)` T1 writes x, `c1` commit, `a1` abort. Here x and y are the stocks of stores 1 and 2.

- **Serial schedule:** one transaction after the other. Always correct, never parallel.
- **Concurrent schedule:** the operations are interleaved.
- **Serializable schedule:** concurrent, with the same effect as some serial schedule.

**Conflict:** two operations conflict when they belong to different transactions, touch the same item, and at least one writes. So `r-w`, `w-r` and `w-w` conflict; `r-r` does not. Two operations that do not conflict can be swapped.

**Conflict serializability:** a schedule is conflict-serializable when swaps of non-conflicting operations turn it into a serial one. To test it, draw the **precedence graph**: one node per transaction, and an edge Ti → Tj when an operation of Ti conflicts with a later one of Tj. The schedule is conflict-serializable if and only if the graph has no cycle.

### A serializable schedule

T1 records a sale in store 1, then one in store 2. T2 reads store 1 for a report, then writes it.

`r1(x) w1(x) r2(x) w2(x) r1(y) w1(y) c1 c2`

Conflicts: `r1(x)–w2(x)`, `w1(x)–r2(x)`, `w1(x)–w2(x)`. All go from T1 to T2.

```mermaid
graph LR
    T1((T1)) -->|x| T2((T2))
```

No cycle. A **topological sort** (take a node without incoming edge, remove it, repeat) gives the equivalent serial order: T1, T2.

### A schedule that is not serializable: the lost update

Two sales of store 1 at the same time. Each reads the stock, subtracts in the application, and writes.

`r1(x) r2(x) w2(x) c2 w1(x) c1`

Conflicts: `r1(x)–w2(x)` gives T1 → T2. `r2(x)–w1(x)` and `w2(x)–w1(x)` give T2 → T1.

```mermaid
graph LR
    T1((T1)) -->|x| T2((T2))
    T2 -->|x| T1
```

A cycle: no serial order gives this result. The sale of T2 is lost.

## 3. The five anomalies

All are run by demo 11 on a small table that it creates and drops. "Seen" is what PostgreSQL 17 really does.

| Anomaly | Schedule | Seen in PostgreSQL | Prevention shown |
|---|---|---|---|
| Lost update | `r1(x) r2(x) w2(x) c2 w1(x) c1` | At `READ COMMITTED`, 90 units instead of 70 | One statement `SET units = units - n`; or `SELECT … FOR UPDATE`; or `REPEATABLE READ` and retry after `40001` |
| Dirty read | `w2(x) r1(x) a2` | **Never.** `READ UNCOMMITTED` is accepted but works as `READ COMMITTED`: a reader takes the last committed version | Nothing to do |
| Inconsistent summary | `r1(x) w2(x) w2(y) c2 r1(y)` | At `READ COMMITTED`, a total of 150 instead of 200 | `REPEATABLE READ`: one snapshot for the whole transaction. A single `SELECT` is always consistent |
| Non-repeatable read | `r1(x) w2(x) c2 r1(x)` | At `READ COMMITTED`, 100 then 80 | `REPEATABLE READ` |
| Phantom read | T1 counts, T2 inserts, T1 counts again | At `READ COMMITTED`, 43 then 44 rows | `REPEATABLE READ` in PostgreSQL, stronger than the SQL standard asks |

| Level | Dirty read | Non-repeatable | Phantom | Write skew |
|---|---|---|---|---|
| `READ UNCOMMITTED` (= `READ COMMITTED` here) | No | Possible | Possible | Possible |
| `READ COMMITTED` (default) | No | Possible | Possible | Possible |
| `REPEATABLE READ` | No | No | No in PostgreSQL | Possible |
| `SERIALIZABLE` | No | No | No | No: one session gets `40001` |

**Write skew** is why `SERIALIZABLE` exists: two sessions read the same total, each writes a different row, and together they break a rule that each one respected (demo 11, case 6).

## 4. Locks and two-phase locking

| Held / asked | S (read) | X (write) |
|---|---|---|
| **S** | Compatible | Waits |
| **X** | Waits | Waits |

**Two-phase locking (theory):** a transaction first only takes locks (growing phase), then only releases them (shrinking phase). This guarantees conflict serializability. Strict 2PL keeps the X locks until the commit, which also avoids cascading aborts.

**Deadlock:** 2PL does not prevent it. T1 holds store 1 and wants store 2, T2 the reverse: a cycle in the waiting graph. PostgreSQL finds the cycle and cancels one session with `40P01`. Taking the locks in the same order everywhere avoids it (demo 11, case 7).

## 5. Timestamp ordering (theory)

Each transaction gets a timestamp TS(T) at its start. Each item keeps R-TS(x), the largest timestamp that read it, and W-TS(x), the largest that wrote it.

| Operation of T | Refused, T restarts, if | Otherwise |
|---|---|---|
| Read x | TS(T) < W-TS(x) | R-TS(x) = max(R-TS(x), TS(T)) |
| Write x | TS(T) < R-TS(x) or TS(T) < W-TS(x) | W-TS(x) = TS(T) |

Example, TS(T1) = 1 and TS(T2) = 2, with the lost update schedule: `r1(x)` gives R-TS = 1, `r2(x)` gives R-TS = 2, `w2(x)` gives W-TS = 2. Then `w1(x)` is refused because 1 < 2: T1 restarts. There is no wait and no deadlock, but there are restarts.

## 6. What PostgreSQL does: MVCC

PostgreSQL uses neither pure 2PL nor pure timestamp ordering. An `UPDATE` writes a new version of the row, and each statement or transaction reads the versions visible in its snapshot.

- Readers do not block writers, and writers do not block readers.
- Two writers of the same row do wait for each other: a row lock is held until the end of the transaction, as in strict 2PL.
- `SERIALIZABLE` adds the detection of dangerous read-write dependencies (serializable snapshot isolation). It may cancel a transaction that was in fact correct, so the application must be ready to retry.

## 7. Four protections in the pipeline, four different roles

| Protection | What it does | What it does not do |
|---|---|---|
| Airflow, `max_active_runs=1` | Only one run of the DAG at a time | Nothing against a script started by hand. It is **not** a database isolation level |
| Table locks, `SHARE ROW EXCLUSIVE` | Two loads run one after the other. `SELECT` still works | Does not tell whose rows are in staging |
| Owner of staging: `staging.stg_batch` with batch, `run_token` and `validated_at` | A run can only validate and load the rows it staged itself, even if another run used the same batch name | Does not replace the locks: it is checked while they are held |
| MVCC and transactions | The dashboard sees the state before or after a load, never the middle | Does not refresh the materialized views |

Isolation level used: `READ COMMITTED`. It is enough because the procedure takes its table locks before it reads. Locks are always taken in the same order: staging, dimensions, sales. `refresh_dashboard` follows it too.

**Retry:** `run_transaction` in [`pipeline_common.py`](../05_airflow/scripts/pipeline_common.py) runs the whole transaction again, up to three attempts, after `40001` or `40P01`. A step that waits more than two minutes for a lock fails with `55P03`, and Airflow starts the task again. A bad file is not repaired by a retry: the failure stays open.

Tests: two loads of the same batch, two loads of different batches, staging replaced before and after the quality gate, with the same name and with another one, and a dashboard read during a load. See [tests/results.md](../tests/results.md).

## 8. Recovery

### Failures

| Failure | Recovery | Who |
|---|---|---|
| A statement or a batch fails | `ROLLBACK`. The old row versions are still there | PostgreSQL |
| The server stops | At restart, the WAL is read again from the last checkpoint | PostgreSQL |
| The disk is lost, or a table is dropped | Restore a backup | Project: `backup_restore.py` |
| A task of the pipeline fails | Run the batch again. The load is atomic and the replay adds nothing | Project |

### Log-based recovery

The rule of **write-ahead logging**: the log record reaches the disk before the data page, and a commit is confirmed only when its log is on disk.

In the course algorithm, after a crash:

- **REDO** the transactions that have a commit in the log;
- **UNDO** those that do not.

A **checkpoint** writes the changed pages to disk, so recovery starts there and not at the beginning of the log.

Example. The checkpoint is written, `day2` commits, `day3` is loading, the server stops.

```text
CHECKPOINT | BEGIN day2 | insert sales | COMMIT day2 | BEGIN day3 | insert sales | crash
```

`day2` is redone from the log. `day3` has no commit: its sales are never visible.

The course algorithm in detail (theory):

- The log holds `<T start>`, `<T, x, old value, new value>`, `<T commit>` and `<T abort>`. It is first written in memory, then flushed to disk.
- **Immediate modification:** a data page may reach the disk before the commit, so both UNDO and REDO are needed. **Deferred modification:** pages are written only after the commit, so REDO is enough.
- After the crash, a first pass reads the log backwards to the checkpoint. A committed transaction goes to the redo-list, any other one to the undo-list. Here: redo-list = {`day2`}, undo-list = {`day3`}.
- UNDO then goes backwards and restores the old values. REDO goes forwards and writes the new values.
- Both are **idempotent**: they write a value and do not add an amount. If the server stops during the recovery, the recovery can start again.

**PostgreSQL has no UNDO phase.** It replays the WAL, and the rows of `day3` stay in the files as versions of a transaction that never committed. MVCC hides them and `VACUUM` removes them later.

### Backups

| | What it saves | In the project |
|---|---|---|
| Full logical backup | The whole database, with `pg_dump` | `backup_restore.py backup` |
| Full physical backup | The data files, with `pg_basebackup` | Not used |
| Incremental backup | Pages changed since the last backup (PostgreSQL 17) or archived WAL | Not used: the database is small |
| Replication | A second server that applies the WAL. It protects from a broken machine, not from a wrong `DELETE`, which is copied too | Not used |

A backup and a load are different things: an **incremental backup** saves changed pages in order to restore a database; an **incremental load** adds the new rows of a source to the warehouse. A full load can rebuild the warehouse from the files, but not its audit history.

Restore order: the group roles first (`00_create_roles.sql`), because `pg_dump` does not save them, then an empty database, then `pg_restore`. `backup_restore.py restore` does the three, then compares row counts, totals, routines, triggers, constraints, policies and privileges with the original.

| Technique | Can lose | Price |
|---|---|---|
| WAL after a crash | Nothing that was committed | None to add: always active |
| Logical backup | All that follows the last backup | Restore time grows with the database |
| Physical backup and archived WAL | Almost nothing | Storage for the WAL, more administration |
| Replication | The last moments, if asynchronous | A second server |

### Two kinds of log

| WAL | Audit tables |
|---|---|
| Written by PostgreSQL for every change | Written by our procedures and triggers for chosen events |
| Binary, recycled after the checkpoints | Readable with SQL, kept |
| Restores the state of the database | Explains who changed what, when, and in which batch |
| Not affected by a rollback | Rolled back with the transaction. This is why failures are logged in a separate one |
