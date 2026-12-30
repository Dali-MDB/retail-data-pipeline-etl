"""Run the KNIME workflow on one batch, check its outputs and publish them.

KNIME writes into a private folder. The files replace the previous ones only when KNIME has succeeded and
every file respects the contract, so a failed run can never leave old or partial files that look current.
"""

import argparse
import os
import re
import shutil
import subprocess
import tempfile
import zipfile
from pathlib import Path
from xml.sax.saxutils import escape

from pipeline_common import (
    DataContractError, KNIME_OUTPUTS, KnimeError, MANIFEST_NAME, batch_name, check_header,
    csv_header_and_rows, output_path, project_root, run_task, write_manifest,
)

# String Configuration node of the workflow -> what its path variable points to.
INPUT_NODES = {"179": "sales", "182": "dim_date", "185": "dim_product", "186": "dim_store"}
OUTPUT_NODES = {
    "188": "fact_sales_processed.csv", "191": "rejected_records.csv", "193": "validated_records.csv",
    "195": "fact_sales_review.csv", "197": "fact_sales_pass.csv", "200": "dim_date_processed.csv",
    "203": "dim_product_processed.csv", "206": "dim_store_processed.csv",
}


def to_win_path(path: Path) -> str:
    """Return the Windows form of a path. Under WSL, KNIME still needs Windows paths."""
    if os.name == "nt":
        return str(path)
    return subprocess.check_output(["wslpath", "-w", str(path)], text=True).strip()


def resolve_input_csv(raw_dir: Path, fallback_dir: Path, candidates: tuple[str, ...]) -> Path:
    """Return the first matching CSV in raw_dir, falling back to fallback_dir."""
    for directory in dict.fromkeys((raw_dir, fallback_dir)):
        for name in candidates:
            if (directory / name).exists():
                return directory / name
    raise FileNotFoundError(f"None of {candidates} found in {raw_dir} or {fallback_dir}")


def patch_knwf(src_knwf: Path, dst_knwf: Path, node_paths: dict[str, str]) -> None:
    """Copy the workflow with the paths of this machine in its twelve String Configuration nodes."""
    pattern = re.compile(r'(<entry\s+key="string"\s+type="xstring"\s+value=")[^"]*(")')
    patched = []
    with zipfile.ZipFile(src_knwf) as zin, zipfile.ZipFile(dst_knwf, "w", zipfile.ZIP_DEFLATED) as zout:
        for item in zin.infolist():
            data = zin.read(item.filename)
            node = re.search(r"/String Configuration \(#(\d+)\)/settings\.xml$", item.filename)
            if node and node.group(1) in node_paths:
                value = escape(node_paths[node.group(1)], {'"': "&quot;"})
                text, count = pattern.subn(lambda m: m.group(1) + value + m.group(2), data.decode("utf-8"), count=1)
                if count == 1:
                    patched.append(node.group(1))
                    data = text.encode("utf-8")
            zout.writestr(item, data)
    if sorted(patched) != sorted(node_paths):
        missing = sorted(set(node_paths) - set(patched))
        raise KnimeError(f"The workflow changed: path node(s) {missing} not found. Update INPUT_NODES and OUTPUT_NODES.")


def check_outputs(folder: Path, raw_sales: Path) -> dict[str, int]:
    """Check headers and row counts of the eight files that KNIME has just written."""
    rows = {}
    for name, expected in KNIME_OUTPUTS.items():
        path = folder / name
        if not path.exists():
            raise KnimeError(f"KNIME did not write {name}")
        columns, rows[name] = csv_header_and_rows(path)
        check_header(path, columns, expected)
    _, delivered = csv_header_and_rows(raw_sales)
    for total, *parts in (
        ("fact_sales_processed.csv", "validated_records.csv", "rejected_records.csv"),
        ("validated_records.csv", "fact_sales_pass.csv", "fact_sales_review.csv"),
    ):
        if rows[total] != sum(rows[part] for part in parts):
            raise DataContractError(f"{total} has {rows[total]} rows, but {parts} hold {[rows[part] for part in parts]}")
    if rows["fact_sales_processed.csv"] != delivered:
        raise DataContractError(f"KNIME read {rows['fact_sales_processed.csv']} of the {delivered} delivered sales")
    return rows


def run_batch(batch: str, export: Path | None = None) -> None:
    root = project_root()
    raw_dir, day1_dir = root / "02_data" / "raw" / batch, root / "02_data" / "raw" / "day1"

    # Sales never fall back to Day 1: a missing file must stop the run.
    inputs = {
        "sales": resolve_input_csv(raw_dir, raw_dir, (f"fact_sales_{batch}.csv", "fact_sales.csv")),
        "dim_date": resolve_input_csv(raw_dir, day1_dir, ("dim_date.csv",)),
        "dim_product": resolve_input_csv(raw_dir, day1_dir, ("dim_product_updates.csv", "dim_product.csv")),
        "dim_store": resolve_input_csv(raw_dir, day1_dir, ("dim_store.csv",)),
    }
    workflow = root / "03_knime" / "retail_data_prep.knwf"
    if export:
        folder = root / "02_data" / "processed" / batch
        patch_knwf(workflow, export, {
            **{node: to_win_path(inputs[name]) for node, name in INPUT_NODES.items()},
            **{node: to_win_path(folder / f"gui_{name}") for node, name in OUTPUT_NODES.items()},
        })
        print(f"Workflow with the paths of this machine: {export}")
        return

    knime_bin = os.environ.get("KNIME_BIN")
    if not knime_bin:
        raise KnimeError("KNIME_BIN is not set. Add the path of the KNIME executable to .env.")

    # From here on, the previous outputs are no longer valid for this batch.
    manifest = output_path(root, batch, MANIFEST_NAME)
    manifest.unlink(missing_ok=True)

    work_dir = Path(tempfile.mkdtemp(prefix=f".knime_{batch}_", dir=root / "02_data"))
    try:
        out_dir = work_dir / "out"
        out_dir.mkdir()
        workflow_copy = work_dir / "workflow.knwf"
        patch_knwf(workflow, workflow_copy, {
            **{node: to_win_path(inputs[name]) for node, name in INPUT_NODES.items()},
            **{node: to_win_path(out_dir / name) for node, name in OUTPUT_NODES.items()},
        })
        print(f"Set the {len(INPUT_NODES) + len(OUTPUT_NODES)} path variables of the workflow.")
        result = subprocess.run(
            [
                knime_bin, "-nosplash", "--launcher.suppressErrors",
                "-application", "com.nodepit.batch.application.NodePitBatchExecutor",
                "-data", to_win_path(work_dir / "workspace"), "-r", "--no-save", to_win_path(workflow_copy),
            ],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace",
        )
        print(result.stdout)
        print(f"KNIME exit code: {result.returncode}")
        if result.returncode != 0:
            raise KnimeError(f"KNIME stopped with exit code {result.returncode}")

        rows = check_outputs(out_dir, inputs["sales"])
        # KNIME needs its four inputs. A dimension borrowed from Day 1 is only context for the workflow:
        # publishing it would overwrite newer prices with the Day 1 values.
        for name in ("dim_date", "dim_product", "dim_store"):
            if inputs[name].parent != raw_dir:
                rows.pop(f"{name}_processed.csv")
                output_path(root, batch, f"{name}_processed.csv").unlink(missing_ok=True)
                print(f"Not published: {name}_processed.csv (no such file in batch '{batch}')")
        for name in rows:
            target = output_path(root, batch, name)
            target.parent.mkdir(parents=True, exist_ok=True)
            os.replace(out_dir / name, target)
        write_manifest(root, batch, inputs["sales"], rows)
        print("Published: " + ", ".join(f"{name}={count}" for name, count in rows.items()))
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--batch", required=True, type=batch_name, help="Batch folder under 02_data/raw/, for example day1")
    parser.add_argument("--export-workflow", type=Path, metavar="FILE",
                        help="Do not run KNIME: write a copy of the workflow with local paths, to open in the KNIME window")
    args = parser.parse_args()
    run_task("run_knime", args.batch, lambda: run_batch(args.batch, args.export_workflow))


if __name__ == "__main__":
    main()
