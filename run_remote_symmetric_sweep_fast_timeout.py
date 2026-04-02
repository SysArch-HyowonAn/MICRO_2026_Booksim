#!/usr/bin/env python3
"""
Sweep remote-only symmetric traffic on B200_Global-like HBMNet settings.

Routings:
- baseline
- fixed_min
- min_adaptive
- min_oblivious
- near_min_random(k=1)
- near_min_random(k=2)

Sizes:
- 2MiB
- 4MiB
- 8MiB
- 16MiB

Timeout policy:
- 5 seconds per MiB
- timed out jobs save partial output to timeout_<logname>.txt
"""

from __future__ import annotations

import argparse
import csv
import re
import subprocess
import tempfile
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from pathlib import Path


ROOT = Path(__file__).resolve().parent
SRC = ROOT / "src"
BOOKSIM = SRC / "booksim"
BASE_CONFIG = SRC / "examples" / "hbmnet_accelsim_config"
MATRIX_DIR = SRC / "examples"

SIZES_MIB = [2, 4, 8, 16]
INJECTION_RATE = 0.8
WORKERS = 6

COMMON_OVERRIDES = {
    "num_xbars": "2",
    "hbm_per_side": "2",
    "sm_per_xbar": "74",
    "l2_per_hbm": "32",
    "baseline_ratio": "0.0",
    "xbar_xbar_latency": "150",
    "mc_mc_latency": "150",
    "xbar_mc_latency": "150",
    "mc_hbm_latency": "100",
    "xbar_xbar_bandwidth": "28",
    "mc_mc_bandwidth": "10",
    "xbar_mc_bandwidth": "8",
    "mc_hbm_bandwidth": "12",
    "num_vcs": "4",
    "vc_buf_size": "128",
    "wait_for_tail_credit": "0",
    "routing_function": "hybrid",
    "sim_type": "moe_accelsim",
    "traffic": "uniform",
    "injection_process": "bernoulli",
    "flit_width_bytes": "40",
}

RUNS = [
    {"scenario": "Remote_Symmetric_Baseline", "routing": "baseline", "near_min_k": "", "is_fabric": 0},
    {"scenario": "Remote_Symmetric_Fabric", "routing": "fixed_min", "near_min_k": "", "is_fabric": 1},
    {"scenario": "Remote_Symmetric_Fabric", "routing": "min_adaptive", "near_min_k": "", "is_fabric": 1},
    {"scenario": "Remote_Symmetric_Fabric", "routing": "min_oblivious", "near_min_k": "", "is_fabric": 1},
    {"scenario": "Remote_Symmetric_Fabric", "routing": "near_min_random", "near_min_k": 1, "is_fabric": 1},
    {"scenario": "Remote_Symmetric_Fabric", "routing": "near_min_random", "near_min_k": 2, "is_fabric": 1},
]


def timeout_for_size(size_mib: int, seconds_per_mib: int) -> int:
    return size_mib * seconds_per_mib


def parse_args():
    parser = argparse.ArgumentParser(description="Sweep remote-only symmetric traffic with fast timeouts.")
    parser.add_argument("--num-vcs", type=int, default=4)
    parser.add_argument("--vc-buf-size", type=int, default=128)
    parser.add_argument("--seconds-per-mib", type=int, default=5)
    parser.add_argument("--result-tag", default="")
    return parser.parse_args()


def routing_label(routing: str, near_min_k) -> str:
    if near_min_k == "":
        return routing
    return f"{routing}(k={near_min_k})"


def safe_name(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "_", name)


def matrix_path_for(size_mib: int) -> Path:
    return MATRIX_DIR / f"remote_symmetric_{size_mib}MiB.matrix"


def make_remote_symmetric_matrix(path: Path, total_mib: float):
    cols = ["Core0", "Core1"] + [f"HBM{i}" for i in range(8)]
    rows = cols[:]
    table = {r: {c: 0.0 for c in cols} for r in rows}

    remote_hbms = {
        "Core0": ["HBM2", "HBM3", "HBM6", "HBM7"],
        "Core1": ["HBM0", "HBM1", "HBM4", "HBM5"],
    }
    hbm_to_remote_core = {
        "HBM0": "Core1",
        "HBM1": "Core1",
        "HBM4": "Core1",
        "HBM5": "Core1",
        "HBM2": "Core0",
        "HBM3": "Core0",
        "HBM6": "Core0",
        "HBM7": "Core0",
    }

    per_direction = total_mib / 2.0
    per_forward = per_direction / sum(len(v) for v in remote_hbms.values())
    per_reverse = per_direction / len(hbm_to_remote_core)

    for core, hbms in remote_hbms.items():
        for hbm in hbms:
            table[core][hbm] = per_forward

    for hbm, core in hbm_to_remote_core.items():
        table[hbm][core] = per_reverse

    lines = ["\tDestination", "Source\t" + "\t".join(cols) + "\t\tRow sum"]
    for row in rows:
        vals = [table[row][col] for col in cols]
        lines.append(
            row + "\t" + "\t".join(f"{v:.6f}" for v in vals) + f"\t\t{sum(vals):.6f}"
        )
    col_sums = [sum(table[row][col] for row in rows) for col in cols]
    lines.append(
        "Col sum\t" + "\t".join(f"{v:.6f}" for v in col_sums) + f"\t\t{sum(col_sums):.6f}"
    )
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


def ensure_matrices():
    MATRIX_DIR.mkdir(parents=True, exist_ok=True)
    for size_mib in SIZES_MIB:
        make_remote_symmetric_matrix(matrix_path_for(size_mib), float(size_mib))


def read_total_mb(matrix_path: Path) -> float:
    for line in reversed(matrix_path.read_text(encoding="utf-8").splitlines()):
        stripped = line.strip()
        if not stripped:
            continue
        if "sum" in stripped.lower():
            for part in reversed(line.split("\t")):
                try:
                    return float(part.strip())
                except ValueError:
                    continue
    raise ValueError(f"Could not parse total MB from {matrix_path}")


def generate_config(overrides: dict[str, str], output_path: Path):
    lines = BASE_CONFIG.read_text(encoding="utf-8").splitlines(keepends=True)
    result = []
    written = set()

    for line in lines:
        stripped = line.strip()
        if stripped.startswith("//") or not stripped:
            result.append(line)
            continue
        match = re.match(r"^(\w+)\s*=", stripped)
        if match and match.group(1) in overrides:
            key = match.group(1)
            result.append(f"{key} = {overrides[key]};\n")
            written.add(key)
        else:
            result.append(line)

    for key, value in overrides.items():
        if key not in written:
            result.append(f"{key} = {value};\n")

    output_path.write_text("".join(result), encoding="utf-8", newline="\n")


def run_booksim(overrides: dict[str, str], result_file: Path, timeout: int) -> str:
    result_file.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", suffix=".cfg", delete=False, newline="\n") as tf:
        cfg_path = Path(tf.name)
    try:
        generate_config(overrides, cfg_path)
        try:
            proc = subprocess.run(
                [str(BOOKSIM), str(cfg_path)],
                cwd=str(SRC),
                capture_output=True,
                text=True,
                timeout=timeout,
            )
            text = proc.stdout + proc.stderr
            result_file.write_text(text, encoding="utf-8", newline="\n")
            return text
        except subprocess.TimeoutExpired as exc:
            timeout_path = result_file.with_name(f"timeout_{result_file.name}")
            stdout = exc.stdout or ""
            stderr = exc.stderr or ""
            if isinstance(stdout, bytes):
                stdout = stdout.decode("utf-8", errors="replace")
            if isinstance(stderr, bytes):
                stderr = stderr.decode("utf-8", errors="replace")
            text = stdout + stderr
            header = (
                f"TIMEOUT after {timeout} seconds\n"
                f"Command: {BOOKSIM} {cfg_path}\n"
                "---- partial output below ----\n"
            )
            timeout_path.write_text(header + text, encoding="utf-8", newline="\n")
            raise
    finally:
        try:
            cfg_path.unlink()
        except OSError:
            pass


def extract(text: str, pattern: str, cast=float):
    match = re.search(pattern, text, re.S)
    if not match:
        return None
    return cast(match.group(1))


def parse_metrics(text: str):
    return {
        "time_taken": extract(text, r"Time taken is\s*(\d+)\s*cycles", int),
        "total_packets": extract(text, r"Total packets\s*=\s*(\d+)", int),
        "pkt_lat_avg": extract(text, r"Packet latency average\s*=\s*([\d.]+)"),
        "pkt_lat_max": extract(text, r"Packet latency average.*?maximum\s*=\s*(\d+)", int),
        "net_lat_avg": extract(text, r"Network latency average\s*=\s*([\d.]+)"),
        "hops_avg": extract(text, r"Hops average\s*=\s*([\d.]+)"),
        "escape_vc_pct": extract(text, r"Escape VC usage\s*=\s*\d+\s*/\s*\d+\s*\(\s*([\d.]+)%\)"),
        "xbar_xbar_sat": extract(text, r"Miss link avg saturation:\s*XBAR_XBAR=([\d.]+)%"),
        "xbar_mc_sat": extract(text, r"Miss link avg saturation:\s*XBAR_XBAR=[\d.]+%\s*XBAR_MC=([\d.]+)%"),
        "mc_mc_sat": extract(text, r"Miss link avg saturation:\s*XBAR_XBAR=[\d.]+%\s*XBAR_MC=[\d.]+%\s*MC_MC=([\d.]+)%"),
        "mc_mc_pct": extract(text, r"MC_MC:\s*\d+\s*\(([\d.]+)%\)"),
    }


def run_job(
    size_mib: int,
    run: dict,
    log_root: Path,
    num_vcs: int,
    vc_buf_size: int,
    seconds_per_mib: int,
) -> dict:
    matrix_path = matrix_path_for(size_mib)
    overrides = dict(COMMON_OVERRIDES)
    overrides.update({
        "num_vcs": str(num_vcs),
        "vc_buf_size": str(vc_buf_size),
        "is_fabric": str(run["is_fabric"]),
        "injection_rate": str(INJECTION_RATE),
        "hybrid_routing": run["routing"],
        "traffic_matrix_file": str(matrix_path.resolve()),
        "moe_total_mb": str(read_total_mb(matrix_path)),
    })
    if run["routing"] == "near_min_random":
        overrides["near_min_k"] = str(run["near_min_k"])

    routing_tag = safe_name(routing_label(run["routing"], run["near_min_k"]))
    log_path = log_root / f"{size_mib}MiB" / f"{run['scenario']}_{routing_tag}_ir{INJECTION_RATE}.txt"
    timeout = timeout_for_size(size_mib, seconds_per_mib)

    row = {
        "scenario": run["scenario"],
        "routing": run["routing"],
        "near_min_k": run["near_min_k"],
        "size_mib": size_mib,
        "timeout_s": timeout,
        "injection_rate": INJECTION_RATE,
        "num_vcs": num_vcs,
        "vc_buf_size": vc_buf_size,
        "status": "ok",
        "error": "",
        "matrix_path": str(matrix_path.resolve()),
        "log_path": str(log_path.resolve()),
        "time_taken": None,
        "total_packets": None,
        "pkt_lat_avg": None,
        "pkt_lat_max": None,
        "net_lat_avg": None,
        "hops_avg": None,
        "escape_vc_pct": None,
        "xbar_xbar_sat": None,
        "xbar_mc_sat": None,
        "mc_mc_sat": None,
        "mc_mc_pct": None,
    }

    try:
        text = run_booksim(overrides, log_path, timeout)
        row.update(parse_metrics(text))
    except Exception as exc:
        row["status"] = "error"
        row["error"] = str(exc)
        timeout_log = log_path.with_name(f"timeout_{log_path.name}")
        if timeout_log.exists():
            row["log_path"] = str(timeout_log.resolve())
    return row


def write_csv(rows: list[dict], csv_path: Path):
    csv_path.parent.mkdir(parents=True, exist_ok=True)
    fieldnames = [
        "scenario",
        "routing",
        "near_min_k",
        "size_mib",
        "timeout_s",
        "injection_rate",
        "num_vcs",
        "vc_buf_size",
        "status",
        "error",
        "matrix_path",
        "log_path",
        "time_taken",
        "total_packets",
        "pkt_lat_avg",
        "pkt_lat_max",
        "net_lat_avg",
        "hops_avg",
        "escape_vc_pct",
        "xbar_xbar_sat",
        "xbar_mc_sat",
        "mc_mc_sat",
        "mc_mc_pct",
    ]
    with open(csv_path, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)


def main():
    args = parse_args()
    tag = args.result_tag or f"vcs{args.num_vcs}_buf{args.vc_buf_size}_spm{args.seconds_per_mib}"
    result_root = ROOT / "results" / f"remote_symmetric_sweep_fast_timeout_{tag}_20260402"
    log_root = result_root / "logs"
    csv_path = result_root / "summary.csv"
    ensure_matrices()
    jobs = [(size_mib, run) for size_mib in SIZES_MIB for run in RUNS]
    rows: list[dict] = []

    with ThreadPoolExecutor(max_workers=WORKERS) as executor:
        future_map = {
            executor.submit(
                run_job,
                size_mib,
                run,
                log_root,
                args.num_vcs,
                args.vc_buf_size,
                args.seconds_per_mib,
            ): (size_mib, run)
            for size_mib, run in jobs
        }
        done_count = 0
        while future_map:
            done, _ = wait(future_map.keys(), return_when=FIRST_COMPLETED)
            for future in done:
                size_mib, run = future_map.pop(future)
                done_count += 1
                row = future.result()
                rows.append(row)
                write_csv(rows, csv_path)
                print(
                    f"[{done_count}/{len(jobs)}] "
                    f"{size_mib}MiB {run['scenario']} {routing_label(run['routing'], run['near_min_k'])} "
                    f"-> {row['status']}"
                )

    print(f"Wrote {csv_path}")


if __name__ == "__main__":
    main()
