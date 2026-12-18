import os
from datetime import datetime
from pathlib import Path

from airflow.providers.standard.operators.bash import BashOperator
from airflow.sdk import DAG, Param


def _load_env(env_path: Path) -> None:
    if not env_path.exists():
        return
    for line in env_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        os.environ.setdefault(key.strip(), val.strip().strip('"').strip("'"))


REPO_ROOT = Path(__file__).resolve().parents[2]
_load_env(REPO_ROOT / ".env")

_env_root = os.environ.get("PROJECT_ROOT")
PROJECT_ROOT = Path(_env_root) if _env_root and Path(_env_root).exists() else REPO_ROOT

BATCH_EXPR = "{{ dag_run.conf.get('batch', params.batch) }}"

LOAD_DW_CMD = (
    f'cd "{PROJECT_ROOT}" && python3 -c "\n'
    "import sys\n"
    "from pathlib import Path\n"
    "from contextlib import closing\n"
    "sys.path.insert(0, '05_airflow/scripts')\n"
    "from load_staging import load_env, get_pg_connection\n"
    "load_env(Path('.env'))\n"
    f"batch = '{BATCH_EXPR}'\n"
    "with closing(get_pg_connection()) as conn:\n"
    "    with conn, conn.cursor() as cur:\n"
    "        cur.execute('SELECT EXISTS (SELECT 1 FROM audit.etl_run_log WHERE batch_name = %s)', (batch,))\n"
    "        already_logged = cur.fetchone()[0]\n"
    "        is_initial = (batch == 'day1') and not already_logged\n"
    "        cur.execute('CALL dw.load_staged_batch(%s, %s)', (batch, is_initial))\n"
    "print(f'Loaded DW for batch={batch} (initial={is_initial})')\n"
    '"'
)

AUDIT_SUMMARY_CMD = (
    f'cd "{PROJECT_ROOT}" && python3 -c "\n'
    "import json, sys\n"
    "from pathlib import Path\n"
    "from contextlib import closing\n"
    "sys.path.insert(0, '05_airflow/scripts')\n"
    "from load_staging import load_env, get_pg_connection\n"
    "load_env(Path('.env'))\n"
    f"batch = '{BATCH_EXPR}'\n"
    "with closing(get_pg_connection()) as conn:\n"
    "    with conn.cursor() as cur:\n"
    "        cur.execute('''SELECT batch_name, load_mode, date_rows_applied, product_rows_applied, "
    "store_rows_applied, accepted_rows, review_rows, sales_inserted, rejected_rows, "
    "quarantine_inserted, loaded_at::text FROM audit.etl_run_log "
    "WHERE batch_name = %s ORDER BY run_id DESC LIMIT 1''', (batch,))\n"
    "        row = cur.fetchone()\n"
    "        cols = [d.name for d in cur.description]\n"
    "        print('ETL Run Summary:', json.dumps(dict(zip(cols, row)), indent=2) if row else 'No run logged')\n"
    "        cur.execute('''SELECT status, count(*) FROM audit.dq_checks_log "
    "WHERE batch_name = %s GROUP BY status ORDER BY status''', (batch,))\n"
    "        print('DQ Summary:', cur.fetchall())\n"
    '"'
)

with DAG(
    dag_id="retail_etl_pipeline",
    description="End-to-end Retail ETL: KNIME -> PostgreSQL staging -> DQ checks -> DW -> Audit",
    start_date=datetime(2026, 1, 1),
    schedule=None,
    catchup=False,
    params={
        "batch": Param("day1", type="string", description="Batch name under 02_data/raw/ (e.g., day1, day2)"),
    },
    tags=["retail", "etl", "knime", "postgres"],
) as dag:
    #initialize the bash operator
    run_knime = BashOperator(
        task_id="run_knime",
        bash_command=f'cd "{PROJECT_ROOT}" && python3 05_airflow/scripts/run_knime.py --batch {BATCH_EXPR}',
    )
    #the load staing 
    load_staging = BashOperator(
        task_id="load_staging",
        bash_command=f'cd "{PROJECT_ROOT}" && python3 05_airflow/scripts/load_staging.py --batch {BATCH_EXPR} --include-quarantine',
    )
    #run checks
    run_dq_checks = BashOperator(
        task_id="run_dq_checks",
        bash_command=f'cd "{PROJECT_ROOT}" && python3 05_airflow/scripts/run_dq_checks.py --batch {BATCH_EXPR}',
    )
    #load data wrangler
    load_dw = BashOperator(
        task_id="load_dw",
        bash_command=LOAD_DW_CMD,
    )
    #audit summary
    audit_summary = BashOperator(
        task_id="audit_summary",
        bash_command=AUDIT_SUMMARY_CMD,
    )

    run_knime >> load_staging >> run_dq_checks >> load_dw >> audit_summary
