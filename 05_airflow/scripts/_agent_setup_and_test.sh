#!/usr/bin/env bash
set -euo pipefail

ROOT=/mnt/d/projects/python/data_engineering/retail-data-pipeline-etl
cd "$ROOT"

# Prefer Linux-home venv (fast); fall back to project .venv-wsl
if [[ -f "$HOME/.venvs/retail-etl/bin/activate" ]]; then
  # shellcheck disable=SC1091
  . "$HOME/.venvs/retail-etl/bin/activate"
elif [[ -f "$ROOT/.venv-wsl/bin/activate" ]]; then
  # shellcheck disable=SC1091
  . "$ROOT/.venv-wsl/bin/activate"
else
  echo "ERROR: no WSL venv found" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1091
. "$ROOT/.env"
set +a

export AIRFLOW_HOME="$ROOT/05_airflow"
export AIRFLOW__CORE__DAGS_FOLDER="$ROOT/05_airflow/dags"
export AIRFLOW__DATABASE__SQL_ALCHEMY_CONN="sqlite:////$ROOT/05_airflow/airflow.db"
export AIRFLOW__CORE__LOAD_EXAMPLES=False
# Ensure DAG BashOperators use the venv python
export PATH="$(dirname "$(which python)"):$PATH"

echo "=== Python/Airflow ==="
which python
python -c "import airflow; print('airflow', airflow.__version__)"
echo "AIRFLOW_HOME=$AIRFLOW_HOME"
echo "SQLALCHEMY=$AIRFLOW__DATABASE__SQL_ALCHEMY_CONN"

CMD="${1:-help}"
shift || true

case "$CMD" in
  import-dag)
    python <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "05_airflow/dags")
import retail_etl_dag as d
print("dag_id:", d.dag.dag_id)
print("tasks:", [t.task_id for t in d.dag.topological_sort()])
for t in d.dag.topological_sort():
    up = sorted(t.upstream_task_ids)
    down = sorted(t.downstream_task_ids)
    print(f"  {t.task_id}: up={up} down={down}")
print("PROJECT_ROOT:", d.PROJECT_ROOT)
print("KNIME_BIN:", __import__("os").environ.get("KNIME_BIN"))
print("KNIME_EXECUTABLE_PATH:", __import__("os").environ.get("KNIME_EXECUTABLE_PATH"))
PY
    ;;
  reserialize)
    airflow dags reserialize
    airflow dags list
    airflow dags list-import-errors
    ;;
  list-tasks)
    airflow tasks list retail_etl_pipeline
    ;;
  test-task)
    TASK_ID="${1:?task_id required}"
    EXEC_DATE="${2:-2026-01-02}"
    echo "Testing task=$TASK_ID logical_date=$EXEC_DATE"
    airflow tasks test retail_etl_pipeline "$TASK_ID" "$EXEC_DATE"
    ;;
  run-script)
    # Direct script run (bypass Airflow)
    SCRIPT="${1:?script required}"
    shift
    python "05_airflow/scripts/$SCRIPT" "$@"
    ;;
  db-counts)
    python <<'PY'
import os
from contextlib import closing
from pathlib import Path
import sys
sys.path.insert(0, "05_airflow/scripts")
from load_staging import load_env, get_pg_connection
load_env(Path(".env"))
queries = [
    ("staging.stg_dim_date", "SELECT count(*) FROM staging.stg_dim_date"),
    ("staging.stg_dim_product", "SELECT count(*) FROM staging.stg_dim_product"),
    ("staging.stg_dim_store", "SELECT count(*) FROM staging.stg_dim_store"),
    ("staging.stg_fact_sales", "SELECT count(*) FROM staging.stg_fact_sales"),
    ("dw.dim_date", "SELECT count(*) FROM dw.dim_date"),
    ("dw.dim_product", "SELECT count(*) FROM dw.dim_product"),
    ("dw.dim_store", "SELECT count(*) FROM dw.dim_store"),
    ("dw.fact_sales", "SELECT count(*) FROM dw.fact_sales"),
    ("audit.etl_run_log", "SELECT count(*) FROM audit.etl_run_log"),
    ("audit.dq_checks_log", "SELECT count(*) FROM audit.dq_checks_log"),
]
with closing(get_pg_connection()) as conn:
    with conn.cursor() as cur:
        for name, q in queries:
            try:
                cur.execute(q)
                print(f"{name}: {cur.fetchone()[0]}")
            except Exception as e:
                conn.rollback()
                print(f"{name}: ERROR {e}")
        cur.execute("""
            SELECT batch_name, load_mode, accepted_rows, review_rows, sales_inserted,
                   rejected_rows, quarantine_inserted, loaded_at::text
            FROM audit.etl_run_log ORDER BY run_id DESC LIMIT 3
        """)
        rows = cur.fetchall()
        print("latest etl_run_log:", rows)
        cur.execute("""
            SELECT batch_name, status, count(*) FROM audit.dq_checks_log
            GROUP BY 1,2 ORDER BY 1,2
        """)
        print("dq_checks_log summary:", cur.fetchall())
PY
    ;;
  help|*)
    echo "Usage: $0 {import-dag|reserialize|list-tasks|test-task <id> [date]|run-script <file> [...]|db-counts}"
    ;;
esac
