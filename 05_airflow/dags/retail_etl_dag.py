import sys
from datetime import datetime, timedelta
from pathlib import Path

from airflow.providers.standard.operators.bash import BashOperator
from airflow.sdk import DAG, Param


REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "05_airflow" / "scripts"))

from pipeline_common import load_env, record_failure, resolve_project_root  # noqa: E402

load_env(REPO_ROOT / ".env")
PROJECT_ROOT = resolve_project_root(REPO_ROOT)

BATCH = "--batch {{ params.batch }}"
ALLOW_REVERT = "{{ '--allow-revert' if params.allow_revert else '' }}"


def log_failure(context, final: bool) -> None:
    """Complete audit.failed_loads. The script has already logged the errors that it could catch.

    A task killed by its timeout cannot log anything itself: the row is then created here.
    """
    task = context["ti"]
    record_failure(context["params"]["batch"], context["run_id"], task.task_id, task.try_number,
                   "TASK_KILLED", type(context.get("exception")).__name__, None, final)


def step(task_id: str, script: str, arguments: str = BATCH) -> BashOperator:
    """Run one script of 05_airflow/scripts with the Python of this Airflow installation."""
    return BashOperator(
        task_id=task_id,
        bash_command=f'cd "{PROJECT_ROOT}" && "{sys.executable}" 05_airflow/scripts/{script} {arguments}',
        # The run id ties the files, the staging rows, the quality results and the load together.
        env={"ETL_RUN_TOKEN": "{{ run_id }}", "ETL_TRY_NUMBER": "{{ ti.try_number }}"},
        append_env=True,
    )


with DAG(
    dag_id="retail_etl_pipeline",
    description="Retail ETL: KNIME -> PostgreSQL staging -> quality gate -> warehouse -> dashboard views -> audit",
    start_date=datetime(2026, 1, 1),
    schedule=None,  # started by hand for each delivered batch; nothing watches the raw folder
    catchup=False,
    max_active_runs=1,  # avoids useless conflicts; the database itself checks who owns the staging rows
    default_args={
        "retries": 2,
        "retry_delay": timedelta(minutes=1),
        "execution_timeout": timedelta(minutes=15),
        "on_retry_callback": lambda context: log_failure(context, final=False),
        "on_failure_callback": lambda context: log_failure(context, final=True),
    },
    params={
        "batch": Param("day1", type="string", pattern="^[A-Za-z0-9_-]+$",
                       description="Batch folder under 02_data/raw/, for example day1 or day2"),
        "allow_revert": Param(False, type="boolean",
                              description="Accept values that return to a version already replaced"),
    },
    tags=["retail", "etl", "knime", "postgres"],
) as dag:
    run_knime = step("run_knime", "run_knime.py")
    load_staging = step("load_staging", "load_staging.py")
    run_dq_checks = step("run_dq_checks", "run_dq_checks.py", f"{BATCH} {ALLOW_REVERT}")
    load_dw = step("load_dw", "load_dw.py", f"{BATCH} {ALLOW_REVERT}")
    refresh_dashboard = step("refresh_dashboard", "refresh_dashboard.py")
    audit_summary = step("audit_summary", "audit_summary.py")

    run_knime >> load_staging >> run_dq_checks >> load_dw >> refresh_dashboard >> audit_summary
