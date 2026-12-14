import argparse
import os
import re
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path
from xml.sax.saxutils import escape


def load_env(env_path: Path) -> None:
    if not env_path.exists():
        return
    for line in env_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        os.environ.setdefault(key.strip(), val.strip().strip('"').strip("'"))


def to_win_path(linux_path: Path) -> str:
    return subprocess.check_output(["wslpath", "-w", str(linux_path)], text=True).strip()


def resolve_input_csv(raw_dir: Path, fallback_dir: Path, candidates: tuple[str, ...]) -> Path:
    """Return the first matching CSV in raw_dir, falling back to fallback_dir."""
    search_dirs = (raw_dir,) if raw_dir == fallback_dir else (raw_dir, fallback_dir)
    for directory in search_dirs:
        for name in candidates:
            candidate = directory / name
            if candidate.exists():
                return candidate
    raise FileNotFoundError(
        f"None of {candidates} found in {raw_dir}"
        + (f" or {fallback_dir}" if fallback_dir != raw_dir else "")
    )


def patch_knwf(
    src_knwf: Path,
    dst_knwf: Path,
    node_paths: dict[str, str],
    win_raw_dir: str,
    win_out_dir: str,
) -> int:
    patched = 0
    hardcoded_base = r"C:\Users\hp\knime-workspace\Workshop02_Data_Preparation_Quality"

    with zipfile.ZipFile(src_knwf, "r") as zin, zipfile.ZipFile(dst_knwf, "w", zipfile.ZIP_DEFLATED) as zout:
        for item in zin.infolist():
            data = zin.read(item.filename)
            if item.filename.endswith("settings.xml"):
                text = data.decode("utf-8")
                modified = False

                for node_id, win_path in node_paths.items():
                    if f"(#{node_id})/settings.xml" in item.filename:
                        safe_val = escape(win_path, {'"': "&quot;"})
                        new_text, count = re.subn(
                            r'(<entry\s+key="string"\s+type="xstring"\s+value=")[^"]*(")',
                            lambda m: f"{m.group(1)}{safe_val}{m.group(2)}",
                            text,
                            count=1,
                        )
                        if count == 1:
                            text = new_text
                            patched += 1
                            modified = True
                        break

                if hardcoded_base in text:
                    specific_replacements = {
                        f"{hardcoded_base}\\raw_data\\fact_sales.csv": node_paths["179"],
                        f"{hardcoded_base}\\raw_data\\dim_date.csv": node_paths["182"],
                        f"{hardcoded_base}\\raw_data\\dim_product.csv": node_paths["185"],
                        f"{hardcoded_base}\\raw_data\\dim_store.csv": node_paths["186"],
                        f"{hardcoded_base}\\output\\rejected_records.csv": node_paths["191"],
                    }
                    for old_path, new_path in specific_replacements.items():
                        text = text.replace(old_path, new_path)
                    text = text.replace(f"{hardcoded_base}\\raw_data", win_raw_dir)
                    text = text.replace(f"{hardcoded_base}\\output", win_out_dir)
                    modified = True

                if modified:
                    data = text.encode("utf-8")

            zout.writestr(item, data)
    return patched


def main() -> None:
    parser = argparse.ArgumentParser(description="Run KNIME workflow via NodePit Batch with dynamic paths.")
    parser.add_argument("--batch", default="day1", help="Input batch folder under 02_data/raw/ (e.g., day1, day2)")
    parser.add_argument("--out-dir", default=None, help="Output folder under 02_data/processed/ (defaults to --batch)")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    load_env(repo_root / ".env")

    project_root = Path(os.environ.get("PROJECT_ROOT", repo_root))
    knime_bin = os.environ["KNIME_BIN"]
    out_name = args.out_dir or args.batch

    raw_dir = project_root / "02_data" / "raw" / args.batch
    fallback_dir = project_root / "02_data" / "raw" / "day1"
    out_dir = project_root / "02_data" / "processed" / out_name
    quarantine_dir = out_dir if args.out_dir else (project_root / "02_data" / "quarantine")
    ws_dir = project_root / "03_knime" / "tmp_ws"
    src_knwf = project_root / "03_knime" / "retail_data_prep.knwf"

    out_dir.mkdir(parents=True, exist_ok=True)
    quarantine_dir.mkdir(parents=True, exist_ok=True)
    ws_dir.mkdir(parents=True, exist_ok=True)

    fact_sales_csv = resolve_input_csv(raw_dir, fallback_dir, (f"fact_sales_{args.batch}.csv", "fact_sales.csv"))
    dim_date_csv = resolve_input_csv(raw_dir, fallback_dir, ("dim_date.csv",))
    dim_product_csv = resolve_input_csv(raw_dir, fallback_dir, ("dim_product_updates.csv", "dim_product.csv"))
    dim_store_csv = resolve_input_csv(raw_dir, fallback_dir, ("dim_store.csv",))

    win_raw_dir = to_win_path(raw_dir)
    win_out_dir = to_win_path(out_dir)

    node_paths = {
        "179": to_win_path(fact_sales_csv),
        "182": to_win_path(dim_date_csv),
        "185": to_win_path(dim_product_csv),
        "186": to_win_path(dim_store_csv),
        "188": to_win_path(out_dir / "fact_sales_processed.csv"),
        "191": to_win_path(quarantine_dir / "rejected_records.csv"),
        "193": to_win_path(out_dir / "validated_records.csv"),
        "195": to_win_path(out_dir / "fact_sales_review.csv"),
        "197": to_win_path(out_dir / "fact_sales_pass.csv"),
        "200": to_win_path(out_dir / "dim_date_processed.csv"),
        "203": to_win_path(out_dir / "dim_product_processed.csv"),
        "206": to_win_path(out_dir / "dim_store_processed.csv"),
    }

    with tempfile.NamedTemporaryFile(suffix=".knwf", dir=project_root / "03_knime", delete=False) as tmp:
        tmp_knwf = Path(tmp.name)

    try:
        patched = patch_knwf(src_knwf, tmp_knwf, node_paths, win_raw_dir, win_out_dir)
        print(f"Patched {patched}/12 String Configuration nodes + hardcoded fallback paths.")

        cmd = [
            knime_bin,
            "-nosplash",
            "--launcher.suppressErrors",
            "-application", "com.nodepit.batch.application.NodePitBatchExecutor",
            "-data", to_win_path(ws_dir),
            "-r",
            "--no-save",
            to_win_path(tmp_knwf),
        ]

        result = subprocess.run(cmd, capture_output=True, text=True)
        if result.stdout:
            print(result.stdout)
        if result.stderr:
            print(result.stderr, file=sys.stderr)

        print(f"KNIME Exit code: {result.returncode}")
        sys.exit(result.returncode)
    finally:
        if tmp_knwf.exists():
            tmp_knwf.unlink()


if __name__ == "__main__":
    main()