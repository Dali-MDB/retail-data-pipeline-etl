# Automated tests

```bash
python tests/run_tests.py            # database, scripts, demos, backup: about two minutes
python tests/run_tests.py --knime    # the same, plus the genuine KNIME on every batch, about four minutes (needs KNIME_BIN)
python tests/run_tests.py --only T23 T33
```

- The tests need a PostgreSQL 16+ server and a superuser, given by the usual settings (`PGHOST`, `PGPORT`, `PGUSER`, ...).
- They create databases named `retail_test_<pid>_*` and drop only those. No existing database is read or changed. The four group roles are created on the server if they are missing.
- Database tests put rows directly in staging, all marked `PASS`, as if KNIME had let every error through. They test the last gate, not KNIME.
- No test simulates KNIME. Without `--knime`, the KNIME tests are reported as `NOT EXECUTED`.
- Synthetic rows never enter the demonstration warehouse.

Results of the last run: [`results.md`](results.md).
