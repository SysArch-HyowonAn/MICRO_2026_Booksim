#!/usr/bin/env python3
"""
Run the B200_Finalized_candidate suite on the latest deadlock-fixed clone.

Fixed environment:
- topology/latency/bandwidth/VC/etc. are pinned below
- injection_rate = 0.8

Traffic families:
- remote_only_symmetric
- symmetric
- MoE k=2,8,16 fabric (GPU-HBM baseline matrix)
- MoE k=2,8,16 offloading (End-to-End H2H matrix), excluding baseline routing

Sizes:
- 2,4,8,16,32,64,128 MiB

Timeouts:
- 2MiB: 20s
- 4MiB: 40s
- 8MiB: 80s
- 16MiB: 160s
- 32MiB: 320s
- 64MiB: 640s
- 128MiB: 1280s
"""

from __future__ import annotations

import argparse
import csv
import json
import re
import shutil
import subprocess
import tempfile
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from pathlib import Path


ROOT = Path(__file__).resolve().parent
SRC = ROOT / "src"
BOOKSIM = SRC / "booksim"
BASE_CONFIG = SRC / "examples" / "hbmnet_accelsim_config"

RESULT_ROOT = ROOT / "results" / "B200_Finalized_candidate_20260402"
LOG_ROOT = RESULT_ROOT / "logs"
PER_SIZE_DIR = RESULT_ROOT / "per_size_csv"
FINAL_CSV = RESULT_ROOT / "summary_all.csv"
ENV_JSON = RESULT_ROOT / "environment.json"
ENV_CFG = RESULT_ROOT / "B200_Finalized_candidate.cfg"

MATRIX_ROOT = SRC / "examples" / "moe" / "B200_Finalized_candidate"
GPU_HBM_DIR = MATRIX_ROOT / "GPU-HBM"
E2E_DIR = MATRIX_ROOT / "End-to-End"
SRC_GPU_HBM_DIR = SRC / "examples" / "moe" / "B100_Global" / "GPU-HBM"
SRC_E2E_DIR = SRC / "examples" / "moe" / "B100_Global" / "End-to-End"

SIZES_MIB = [2, 4, 8, 16, 32, 64, 128]
TOPK_VALUES = [2, 8, 16]
WORKERS = 10

TIMEOUTS = {
    2: 20,
    4: 40,
    8: 80,
    16: 160,
    32: 320,
    64: 640,
    128: 1280,
}

ROUTINGS = [
    {"routing": "baseline", "near_min_k": "", "is_fabric": 0, "routing_label": "baseline"},
    {"routing": "fixed_min", "near_min_k": "", "is_fabric": 1, "routing_label": "fixed_min"},
    {"routing": "min_adaptive", "near_min_k": "", "is_fabric": 1, "routing_label": "min_adaptive"},
    {"routing": "min_oblivious", "near_min_k": "", "is_fabric": 1, "routing_label": "min_oblivious"},
    {"routing": "near_min_random", "near_min_k": 1, "is_fabric": 1, "routing_label": "near_min_random_1"},
    {"routing": "near_min_random", "near_min_k": 2, "is_fabric": 1, "routing_label": "near_min_random_2"},
]

B200_FINALIZED_CANDIDATE = {
    "name": "B200_Finalized_candidate",
    "topology": "hbmnet_accelsim",
    "num_xbars": 2,
    "hbm_per_side": 2,
    "sm_per_xbar": 74,
    "l2_per_hbm": 32,
    "l2_interleave": 0,
    "baseline_ratio": 0.0,
    "xbar_xbar_latency": 150,
    "xbar_hbm_latency": 30,
    "xbar_mc_latency": 150,
    "mc_hbm_latency": 100,
    "mc_mc_latency": 150,
    "xbar_xbar_bandwidth": 28,
    "xbar_hbm_bandwidth": 8,
    "xbar_mc_bandwidth": 8,
    "mc_hbm_bandwidth": 12,
    "mc_mc_bandwidth": 10,
    "num_vcs": 4,
    "vc_buf_size": 128,
    "wait_for_tail_credit": 0,
    "routing_function": "hybrid",
    "ugal_threshold": 50,
    "ugal_intm_select": 0,
    "near_min_penalty": 1.0,
    "near_min_strict": 0,
    "near_min_remote_only": 1,
    "inject_latency": 50,
    "eject_latency": 50,
    "vc_allocator": "islip",
    "sw_allocator": "islip",
    "alloc_iters": 1,
    "credit_delay": 0,
    "routing_delay": 0,
    "vc_alloc_delay": 1,
    "sw_alloc_delay": 1,
    "input_speedup": 1,
    "output_speedup": 1,
    "internal_speedup": 2.0,
    "hbm_internal_speedup": 10.0,
    "traffic": "uniform",
    "injection_process": "bernoulli",
    "packet_size": 1,
    "use_read_write": 0,
    "latency_thres": 20000.0,
    "sim_type": "moe_accelsim",
    "injection_rate": 0.8,
    "flit_width_bytes": 40,
    "read_request_begin_vc": 0,
    "read_request_end_vc": 3,
    "read_reply_begin_vc": 0,
    "read_reply_end_vc": 3,
    "write_request_begin_vc": 0,
    "write_request_end_vc": 3,
    "write_reply_begin_vc": 0,
    "write_reply_size": 1,
    "read_request_size": 1,
    "read_reply_size": 1,
    "write_request_size": 1,
}


def safe_name(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "_", name)


def parse_args():
    parser = argparse.ArgumentParser(description="Run the B200_Finalized_candidate suite.")
    parser.add_argument("--resume", action="store_true", help="Skip rows already present in summary_all.csv.")
    parser.add_argument("--retry-timeouts", action="store_true", help="Rerun only rows currently marked as timeout in summary_all.csv.")
    parser.add_argument("--timeout-multiplier", type=float, default=1.0, help="Multiply per-size timeout by this factor.")
    parser.add_argument(
        "--rerun-corrected-subset",
        action="store_true",
        help="Rerun all min_oblivious rows and all MoE fabric rows, replacing prior CSV entries.",
    )
    return parser.parse_args()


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
        "mc_hbm_sat": extract(text, r"\[MC_HBM\] avg_sat=([\d.]+)%"),
        "mc_mc_sat": extract(text, r"Miss link avg saturation:\s*XBAR_XBAR=[\d.]+%\s*XBAR_MC=[\d.]+%\s*MC_MC=([\d.]+)%"),
        "mc_mc_pct": extract(text, r"MC_MC:\s*\d+\s*\(([\d.]+)%\)"),
        "deadlock_warning_count": len(re.findall(r"Possible network deadlock", text)),
    }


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
    raise ValueError(f"Could not read total MB from {matrix_path}")


def scale_matrix_file(src: Path, dst: Path, ratio: float):
    lines = src.read_text(encoding="utf-8").splitlines()
    out_lines = []
    for line in lines:
        parts = line.split("\t")
        new_parts = []
        for part in parts:
            stripped = part.strip()
            if not stripped:
                new_parts.append(part)
                continue
            try:
                value = float(stripped)
                new_parts.append(f"{value * ratio:.6f}")
            except ValueError:
                new_parts.append(part)
        out_lines.append("\t".join(new_parts))
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text("\n".join(out_lines) + "\n", encoding="utf-8", newline="\n")


def ensure_matrix(dst_dir: Path, src_dir: Path, mode: str, topk: int, size_mib: int):
    dst = dst_dir / f"moe_matrix_{mode}_k{topk}_{size_mib}MiB"
    if dst.exists():
        return dst

    candidates = [
        src_dir / f"moe_matrix_{mode}_k{topk}_{size_mib}MiB",
        src_dir / f"moe_matrix_{mode}_k{topk}_8MiB",
        src_dir / f"moe_matrix_{mode}_k{topk}_16MiB",
        src_dir / f"moe_matrix_{mode}_k{topk}_128MiB",
    ]
    for candidate in candidates:
        if not candidate.exists():
            continue
        if candidate.name.endswith(f"_{size_mib}MiB"):
            shutil.copyfile(candidate, dst)
            return dst
        base_size = int(re.search(r"_(\d+)MiB$", candidate.name).group(1))
        scale_matrix_file(candidate, dst, size_mib / base_size)
        return dst
    raise FileNotFoundError(f"No source matrix for mode={mode} k={topk} size={size_mib}MiB")


def make_symmetric_matrix(path: Path, total_mib: float):
    cols = ["Core0", "Core1"] + [f"HBM{i}" for i in range(8)]
    rows = cols[:]
    table = {r: {c: 0.0 for c in cols} for r in rows}
    per_direction = total_mib / 2.0
    per_cell = per_direction / (2 * 8)
    for src in ("Core0", "Core1"):
        for dst in [f"HBM{i}" for i in range(8)]:
            table[src][dst] = per_cell
    for src in [f"HBM{i}" for i in range(8)]:
        for dst in ("Core0", "Core1"):
            table[src][dst] = per_cell
    write_matrix(path, cols, rows, table)


def make_remote_only_symmetric_matrix(path: Path, total_mib: float):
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
    write_matrix(path, cols, rows, table)


def write_matrix(path: Path, cols: list[str], rows: list[str], table: dict[str, dict[str, float]]):
    lines = ["\tDestination", "Source\t" + "\t".join(cols) + "\t\tRow sum"]
    for row in rows:
        vals = [table[row][col] for col in cols]
        lines.append(row + "\t" + "\t".join(f"{v:.6f}" for v in vals) + f"\t\t{sum(vals):.6f}")
    col_sums = [sum(table[row][col] for row in rows) for col in cols]
    lines.append("Col sum\t" + "\t".join(f"{v:.6f}" for v in col_sums) + f"\t\t{sum(col_sums):.6f}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


def save_environment_snapshot():
    RESULT_ROOT.mkdir(parents=True, exist_ok=True)
    ENV_JSON.write_text(json.dumps(B200_FINALIZED_CANDIDATE, indent=2), encoding="utf-8")
    generate_config({k: str(v) for k, v in B200_FINALIZED_CANDIDATE.items() if k != "name"}, ENV_CFG)


def ensure_inputs():
    GPU_HBM_DIR.mkdir(parents=True, exist_ok=True)
    E2E_DIR.mkdir(parents=True, exist_ok=True)
    for size_mib in SIZES_MIB:
        make_symmetric_matrix(GPU_HBM_DIR / f"symmetric_{size_mib}MiB.matrix", float(size_mib))
        make_remote_only_symmetric_matrix(GPU_HBM_DIR / f"remote_only_symmetric_{size_mib}MiB.matrix", float(size_mib))
        for topk in TOPK_VALUES:
            ensure_matrix(GPU_HBM_DIR, SRC_GPU_HBM_DIR, "baseline", topk, size_mib)
            ensure_matrix(E2E_DIR, SRC_E2E_DIR, "baseline", topk, size_mib)
            ensure_matrix(E2E_DIR, SRC_E2E_DIR, "H2H", topk, size_mib)


def build_jobs():
    jobs = []

    for size_mib in SIZES_MIB:
        for routing in ROUTINGS:
            jobs.append({
                "traffic_family": "remote_only_symmetric",
                "traffic_variant": "",
                "size_mib": size_mib,
                "routing": routing["routing"],
                "routing_label": routing["routing_label"],
                "near_min_k": routing["near_min_k"],
                "is_fabric": routing["is_fabric"],
                "matrix_path": GPU_HBM_DIR / f"remote_only_symmetric_{size_mib}MiB.matrix",
            })
            jobs.append({
                "traffic_family": "symmetric",
                "traffic_variant": "",
                "size_mib": size_mib,
                "routing": routing["routing"],
                "routing_label": routing["routing_label"],
                "near_min_k": routing["near_min_k"],
                "is_fabric": routing["is_fabric"],
                "matrix_path": GPU_HBM_DIR / f"symmetric_{size_mib}MiB.matrix",
            })

        for topk in TOPK_VALUES:
            for routing in ROUTINGS:
                jobs.append({
                    "traffic_family": f"moe_k{topk}",
                    "traffic_variant": "fabric",
                    "size_mib": size_mib,
                    "routing": routing["routing"],
                    "routing_label": routing["routing_label"],
                    "near_min_k": routing["near_min_k"],
                    "is_fabric": routing["is_fabric"],
                    "topk": topk,
                    "matrix_path": E2E_DIR / f"moe_matrix_baseline_k{topk}_{size_mib}MiB",
                })
            for routing in ROUTINGS:
                if routing["routing"] == "baseline":
                    continue
                jobs.append({
                    "traffic_family": f"moe_k{topk}",
                    "traffic_variant": "offloading",
                    "size_mib": size_mib,
                    "routing": routing["routing"],
                    "routing_label": routing["routing_label"],
                    "near_min_k": routing["near_min_k"],
                    "is_fabric": 1,
                    "topk": topk,
                    "matrix_path": E2E_DIR / f"moe_matrix_H2H_k{topk}_{size_mib}MiB",
                })
    return jobs


def job_key(job: dict):
    return (
        job["size_mib"],
        job["traffic_family"],
        job["traffic_variant"],
        str(job.get("topk", "")),
        job["routing_label"],
    )


def log_path_for(job: dict) -> Path:
    variant = job["traffic_variant"] or "plain"
    size_dir = f"{job['size_mib']}MiB"
    family_dir = f"{job['traffic_family']}_{variant}"
    filename = f"{job['routing_label']}_ir{B200_FINALIZED_CANDIDATE['injection_rate']}.txt"
    return LOG_ROOT / size_dir / family_dir / filename


def run_booksim(job: dict, timeout_multiplier: float = 1.0) -> dict:
    matrix_path = job["matrix_path"]
    overrides = {k: str(v) for k, v in B200_FINALIZED_CANDIDATE.items() if k != "name"}
    overrides.update({
        "is_fabric": str(job["is_fabric"]),
        "hybrid_routing": job["routing"],
        "traffic_matrix_file": str(matrix_path.resolve()),
        "moe_total_mb": str(read_total_mb(matrix_path)),
    })
    if job["routing"] == "near_min_random":
        overrides["near_min_k"] = str(job["near_min_k"])

    result_file = log_path_for(job)
    result_file.parent.mkdir(parents=True, exist_ok=True)
    timeout = int(TIMEOUTS[job["size_mib"]] * timeout_multiplier)
    with tempfile.NamedTemporaryFile("w", suffix=".cfg", delete=False, newline="\n") as tf:
        cfg_path = Path(tf.name)

    row = {
        "env_name": B200_FINALIZED_CANDIDATE["name"],
        "traffic_family": job["traffic_family"],
        "traffic_variant": job["traffic_variant"],
        "topk": job.get("topk", ""),
        "size_mib": job["size_mib"],
        "routing": job["routing"],
        "routing_label": job["routing_label"],
        "near_min_k": job["near_min_k"],
        "is_fabric": job["is_fabric"],
        "timeout_s": timeout,
        "status": "ok",
        "error": "",
        "matrix_path": str(matrix_path.resolve()),
        "log_path": str(result_file.resolve()),
        "time_taken": None,
        "total_packets": None,
        "pkt_lat_avg": None,
        "pkt_lat_max": None,
        "net_lat_avg": None,
        "hops_avg": None,
        "escape_vc_pct": None,
        "xbar_xbar_sat": None,
        "xbar_mc_sat": None,
        "mc_hbm_sat": None,
        "mc_mc_sat": None,
        "mc_mc_pct": None,
        "deadlock_warning_count": None,
    }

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
            row.update(parse_metrics(text))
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
            row["status"] = "timeout"
            row["error"] = str(exc)
            row["log_path"] = str(timeout_path.resolve())
            row.update(parse_metrics(text))
    finally:
        try:
            cfg_path.unlink()
        except OSError:
            pass
    return row


def sort_rows(rows: list[dict]) -> list[dict]:
    traffic_order = {
        "remote_only_symmetric": 0,
        "symmetric": 1,
        "moe_k2": 2,
        "moe_k8": 3,
        "moe_k16": 4,
    }
    variant_order = {"": 0, "plain": 0, "fabric": 1, "offloading": 2}
    routing_order = {
        "baseline": 0,
        "fixed_min": 1,
        "min_adaptive": 2,
        "min_oblivious": 3,
        "near_min_random_1": 4,
        "near_min_random_2": 5,
    }
    return sorted(
        rows,
        key=lambda r: (
            r["size_mib"],
            traffic_order.get(r["traffic_family"], 99),
            variant_order.get(r["traffic_variant"], 99),
            routing_order.get(r["routing_label"], 99),
        ),
    )


def write_csv(path: Path, rows: list[dict]):
    rows = sort_rows(rows)
    path.parent.mkdir(parents=True, exist_ok=True)
    fieldnames = [
        "env_name",
        "size_mib",
        "traffic_family",
        "traffic_variant",
        "topk",
        "routing",
        "routing_label",
        "near_min_k",
        "is_fabric",
        "timeout_s",
        "status",
        "error",
        "time_taken",
        "total_packets",
        "pkt_lat_avg",
        "pkt_lat_max",
        "net_lat_avg",
        "hops_avg",
        "escape_vc_pct",
        "xbar_xbar_sat",
        "xbar_mc_sat",
        "mc_hbm_sat",
        "mc_mc_sat",
        "mc_mc_pct",
        "deadlock_warning_count",
        "matrix_path",
        "log_path",
    ]
    with open(path, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)


def main():
    args = parse_args()
    save_environment_snapshot()
    ensure_inputs()
    jobs = build_jobs()
    rows: list[dict] = []
    rows_by_size: dict[int, list[dict]] = {size: [] for size in SIZES_MIB}
    existing_by_key: dict[tuple, dict] = {}

    if (args.resume or args.retry_timeouts or args.rerun_corrected_subset) and FINAL_CSV.exists():
        with open(FINAL_CSV, newline="", encoding="utf-8") as f:
            rows = list(csv.DictReader(f))
        for row in rows:
            row["size_mib"] = int(row["size_mib"])
            rows_by_size[row["size_mib"]].append(row)
            existing_by_key[(
                int(row["size_mib"]),
                row["traffic_family"],
                row["traffic_variant"],
                str(row["topk"]),
                row["routing_label"],
            )] = row
    if args.rerun_corrected_subset:
        rerun_keys = {
            key for key, row in existing_by_key.items()
            if (
                row.get("routing_label") == "min_oblivious"
                or (row.get("traffic_family", "").startswith("moe_k") and row.get("traffic_variant") == "fabric")
            )
        }
        jobs = [job for job in jobs if job_key(job) in rerun_keys]
        rows = [
            row for row in rows
            if not (
                row.get("routing_label") == "min_oblivious"
                or (row.get("traffic_family", "").startswith("moe_k") and row.get("traffic_variant") == "fabric")
            )
        ]
        rows_by_size = {size: [] for size in SIZES_MIB}
        for row in rows:
            rows_by_size[int(row["size_mib"])].append(row)
    elif args.retry_timeouts:
        timeout_keys = {
            key for key, row in existing_by_key.items()
            if row.get("status") == "timeout"
        }
        jobs = [job for job in jobs if job_key(job) in timeout_keys]
        rows = [row for row in rows if row.get("status") != "timeout"]
        rows_by_size = {size: [] for size in SIZES_MIB}
        for row in rows:
            rows_by_size[int(row["size_mib"])].append(row)
    elif args.resume and FINAL_CSV.exists():
        completed = {
            (
                int(row["size_mib"]),
                row["traffic_family"],
                row["traffic_variant"],
                str(row["topk"]),
                row["routing_label"],
            )
            for row in rows
        }
        jobs = [job for job in jobs if job_key(job) not in completed]

    with ThreadPoolExecutor(max_workers=WORKERS) as executor:
        future_map = {
            executor.submit(run_booksim, job, args.timeout_multiplier): job
            for job in jobs
        }
        done_count = 0
        while future_map:
            done, _ = wait(future_map.keys(), return_when=FIRST_COMPLETED)
            for future in done:
                job = future_map.pop(future)
                done_count += 1
                row = future.result()
                rows.append(row)
                rows_by_size[row["size_mib"]].append(row)
                write_csv(FINAL_CSV, rows)
                write_csv(PER_SIZE_DIR / f"summary_{row['size_mib']}MiB.csv", rows_by_size[row["size_mib"]])
                print(
                    f"[{done_count}/{len(jobs)}] "
                    f"{row['size_mib']}MiB {row['traffic_family']} {row['traffic_variant'] or 'plain'} "
                    f"{row['routing_label']} -> {row['status']}"
                )

    print(f"Wrote {FINAL_CSV}")


if __name__ == "__main__":
    main()
