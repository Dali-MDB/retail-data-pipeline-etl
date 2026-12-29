"""Fallback when Airflow is not available: run the six steps of the DAG in the same order.

    python 05_airflow/scripts/run_without_airflow.py --batch day2

The steps, their checks and the run token are those of the DAG. There is no scheduling, no retry, no timeout
and no run history. With --skip-knime, the KNIME outputs already published in 02_data are used.
"""

import argparse
import os
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

from pipeline_common import batch_name

STEPS = ("run_knime", "load_staging", "run_dq_checks", "load_dw", "refresh_dashboard", "audit_summary")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--batch", required=True, type=batch_name)
    parser.add_argument("--skip-knime", action="store_true", help="use the published KNIME outputs")
    parser.add_argument("--allow-revert", action="store_true", help="accept values that return to a previous version")
    args = parser.parse_args()

    environment = {key: value for key, value in os.environ.items() if key != "ETL_RUN_TOKEN"}
    if not args.skip_knime:
        # The outputs carry the run token, so the token is shared only when this run produces them.
        environment["ETL_RUN_TOKEN"] = f"manual__{datetime.now(timezone.utc).isoformat(timespec='seconds')}"
    for step in STEPS[args.skip_knime:]:
        print(f"\n=== {step} ===", flush=True)
        command = [sys.executable, str(Path(__file__).with_name(f"{step}.py")), "--batch", args.batch]
        if args.allow_revert and step in ("run_dq_checks", "load_dw"):
            command.append("--allow-revert")
        if subprocess.run(command, env=environment).returncode:
            sys.exit(f"Stopped at {step}: the next steps were not run.")


if __name__ == "__main__":
    main()
