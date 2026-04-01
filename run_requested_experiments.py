#!/usr/bin/env python3
"""
Run the user-requested B100_Global experiments and collect results into CSV.

This script handles two workloads:
1. MoE matrix-driven runs at 2MiB
2. Core-to-HBM uniform-random request/reply latency runs
"""

import csv
import os
import re
import subprocess
import tempfile
from pathlib import Path

from experiments_loader import load_experiments

ROOT = Path(__file__).resolve().parent
BOOKSIM = ROOT / "src" / "booksim"
BASE_CONFIG = ROOT / "src" / "examples" / "hbmnet_accelsim_config"
MATRIX_DIR = ROOT / "src" / "examples" / "moe" / "B100_Global" / "End-to-End"
RESULT_ROOT = ROOT / "results" / "requested_20260331"
CSV_PATH = RESULT_ROOT / "requested_results.csv"

PORTS_PER_UNIT = 7
STRUCTURES, BANDWIDTHS = load_experiments(str(ROOT / "experiments.csv"))


def parse_matrix(path: Path):
    with open(path, "r", newline="") as f:
        lines = [line.rstrip("\r\n") for line in f]

    rows = []
    for line in lines:
        parts = line.split("\t")
        if not any(part.strip() for part in parts):
            rows.append(parts)
            continue
        first = parts[0].strip()
        if first.startswith("HBM") or first == "Col sum":
            rows.append(parts)
        else:
            rows.append(parts)
    return rows


def scale_matrix_file(src: Path, dst: Path, ratio: float):
    with open(src, "r", newline="") as f:
        lines = [line.rstrip("\r\n") for line in f]

    out_lines = []
    for line in lines:
        parts = line.split("\t")
        if not any(part.strip() for part in parts):
            out_lines.append(line)
            continue

        first = parts[0].strip()
        if first.startswith("HBM") or first == "Col sum":
            new_parts = [parts[0]]
            for part in parts[1:]:
                stripped = part.strip()
                if not stripped:
                    new_parts.append(part)
                    continue
                try:
                    val = float(stripped)
                    new_parts.append(f"{val * ratio:.6f}")
                except ValueError:
                    new_parts.append(part)
            out_lines.append("\t".join(new_parts))
        else:
            out_lines.append(line)

    dst.write_text("\n".join(out_lines) + "\n", encoding="utf-8", newline="\n")


def ensure_2mib_matrices():
    ratio = 2 / 128
    for mode in ("baseline", "H2H"):
        for topk in (2, 16):
            src = MATRIX_DIR / f"moe_matrix_{mode}_k{topk}_128MiB"
            dst = MATRIX_DIR / f"moe_matrix_{mode}_k{topk}_2MiB"
            if not dst.exists():
                scale_matrix_file(src, dst, ratio)


def bw_overrides(name: str):
    bw = BANDWIDTHS[name]
    return {
        "l2_per_hbm": str(bw["l2_per_hbm"]),
        "xbar_xbar_bandwidth": str(round(bw["gpu_gpu"] * PORTS_PER_UNIT)),
        "xbar_hbm_bandwidth": str(round(bw["gpu_hbm"] * PORTS_PER_UNIT)),
        "xbar_mc_bandwidth": str(round(bw["gpu_hbm"] * PORTS_PER_UNIT)),
        "mc_hbm_bandwidth": str(round(bw["tsv"] * PORTS_PER_UNIT)),
        "mc_mc_bandwidth": str(round(bw["hbm_hbm"] * PORTS_PER_UNIT)),
    }


def struct_overrides(name: str):
    s = STRUCTURES[name]
    return {
        "num_xbars": str(s["num_xbars"]),
        "hbm_per_side": str(s["hbm_per_side"]),
        "sm_per_xbar": str(s["sm_per_xbar"]),
    }


def generate_config(overrides: dict, output_path: Path):
    with open(BASE_CONFIG, "r", encoding="utf-8") as f:
        lines = f.readlines()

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


def read_total_mb(matrix_path: Path):
    with open(matrix_path, "r", encoding="utf-8") as f:
        lines = f.readlines()
    for line in reversed(lines):
        stripped = line.strip()
        if not stripped:
            continue
        if "sum" in stripped.lower():
            parts = stripped.split("\t")
            for part in reversed(parts):
                try:
                    return float(part.strip())
                except ValueError:
                    continue
    raise ValueError(f"Could not read total MB from {matrix_path}")


def extract_metric(text: str, pattern: str, cast=float):
    match = re.search(pattern, text)
    if not match:
        return None
    return cast(match.group(1))


def run_booksim(overrides: dict, result_file: Path, timeout: int):
    result_file.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", suffix=".cfg", delete=False, newline="\n") as tf:
        cfg_path = Path(tf.name)
    try:
        generate_config(overrides, cfg_path)
        proc = subprocess.run(
            [str(BOOKSIM), str(cfg_path)],
            cwd=str(ROOT / "src"),
            capture_output=True,
            text=True,
            timeout=timeout,
        )
        text = proc.stdout + proc.stderr
        result_file.write_text(text, encoding="utf-8", newline="\n")
        return text
    finally:
        try:
            cfg_path.unlink()
        except OSError:
            pass


def parse_result(text: str):
    return {
        "time_taken": extract_metric(text, r"Time taken is\s*(\d+)\s*cycles", int),
        "total_packets": extract_metric(text, r"Total packets\s*=\s*(\d+)", int),
        "pkt_lat_avg": extract_metric(text, r"Packet latency average\s*=\s*([\d.]+)"),
        "hops_avg": extract_metric(text, r"Hops average\s*=\s*([\d.]+)"),
        "escape_vc_pct": extract_metric(text, r"Escape VC usage\s*=\s*\d+\s*/\s*\d+\s*\(\s*([\d.]+)%\)"),
    }


def build_moe_jobs():
    jobs = []
    bandwidth = "Sanity_B100"
    common = {}
    common.update(struct_overrides("B100_Global"))
    common.update(bw_overrides(bandwidth))

    for topk in (2, 16):
        jobs.append({
            "workload": "moe",
            "scenario": "Baseline",
            "routing": "baseline",
            "near_min_k": "",
            "is_fabric": 0,
            "injection_rate": 0.3,
            "matrix_mode": "baseline",
            "topk": topk,
            "size_mib": 2,
            "bandwidth": bandwidth,
            "overrides": dict(common),
        })

    routing_jobs = [
        ("min_oblivious", ""),
        ("fixed_min", ""),
        ("near_min_random", 1),
        ("near_min_random", 2),
    ]
    for scenario, matrix_mode, injection_rate in (
        ("Fabric", "baseline", 0.3),
        ("Offloading", "H2H", 1.0),
    ):
        for routing, near_min_k in routing_jobs:
            for topk in (2, 16):
                jobs.append({
                    "workload": "moe",
                    "scenario": scenario,
                    "routing": routing,
                    "near_min_k": near_min_k,
                    "is_fabric": 1,
                    "injection_rate": injection_rate,
                    "matrix_mode": matrix_mode,
                    "topk": topk,
                    "size_mib": 2,
                    "bandwidth": bandwidth,
                    "overrides": dict(common),
                })
    return jobs


def build_gpu_rr_jobs():
    jobs = []
    bandwidth = "Sanity_B100"
    common = {}
    common.update(struct_overrides("B100_Global"))
    common.update(bw_overrides(bandwidth))
    routing_jobs = [
        ("min_oblivious", ""),
        ("fixed_min", ""),
        ("near_min_random", 1),
        ("near_min_random", 2),
    ]
    for scenario, is_fabric in (("GPU_RR_Baseline", 0), ("GPU_RR_Fabric", 1)):
        for routing, near_min_k in routing_jobs:
            jobs.append({
                "workload": "gpu_request_reply",
                "scenario": scenario,
                "routing": routing,
                "near_min_k": near_min_k,
                "is_fabric": is_fabric,
                "injection_rate": 0.3,
                "matrix_mode": "",
                "topk": "",
                "size_mib": "",
                "bandwidth": bandwidth,
                "overrides": dict(common),
            })
    return jobs


def main():
    ensure_2mib_matrices()
    RESULT_ROOT.mkdir(parents=True, exist_ok=True)

    rows = []
    jobs = build_moe_jobs() + build_gpu_rr_jobs()
    total = len(jobs)

    for idx, job in enumerate(jobs, 1):
        routing_label = job["routing"]
        if job["near_min_k"] != "":
            routing_label = f"{routing_label}(k={job['near_min_k']})"

        if job["workload"] == "moe":
            matrix_path = MATRIX_DIR / f"moe_matrix_{job['matrix_mode']}_k{job['topk']}_{job['size_mib']}MiB"
            total_mb = read_total_mb(matrix_path)
            overrides = {
                "is_fabric": str(job["is_fabric"]),
                "traffic_matrix_file": str(matrix_path.resolve()),
                "moe_total_mb": str(total_mb),
                "injection_rate": str(job["injection_rate"]),
                "routing_function": "hybrid",
                "hybrid_routing": job["routing"],
                "sim_type": "moe_accelsim",
                "traffic": "uniform",
                "injection_process": "bernoulli",
            }
            if job["routing"] == "near_min_random":
                overrides["near_min_k"] = str(job["near_min_k"])
            overrides.update(job["overrides"])
            result_file = RESULT_ROOT / "moe_logs" / job["scenario"] / f"{routing_label}_k{job['topk']}_2MiB_ir{job['injection_rate']}.txt"
            timeout = 300
        else:
            overrides = {
                "is_fabric": str(job["is_fabric"]),
                "injection_rate": str(job["injection_rate"]),
                "routing_function": "hybrid",
                "hybrid_routing": job["routing"],
                "sim_type": "latency",
                "traffic": "gpu",
                "injection_process": "gpu_bernoulli",
                "use_read_write": "1",
                "baseline_ratio": "0.0",
            }
            if job["routing"] == "near_min_random":
                overrides["near_min_k"] = str(job["near_min_k"])
            overrides.update(job["overrides"])
            result_file = RESULT_ROOT / "gpu_rr_logs" / job["scenario"] / f"{routing_label}_ir{job['injection_rate']}.txt"
            timeout = 300

        print(f"[{idx}/{total}] {job['workload']} {job['scenario']} {routing_label}")
        text = run_booksim(overrides, result_file, timeout)
        parsed = parse_result(text)
        row = {
            "workload": job["workload"],
            "structure": "B100_Global",
            "bandwidth": job["bandwidth"],
            "scenario": job["scenario"],
            "routing_function": job["routing"],
            "near_min_k": job["near_min_k"],
            "injection_rate": job["injection_rate"],
            "topk": job["topk"],
            "size_mib": job["size_mib"],
            "time_taken": parsed["time_taken"],
            "total_packets": parsed["total_packets"],
            "pkt_lat_avg": parsed["pkt_lat_avg"],
            "hops_avg": parsed["hops_avg"],
            "escape_vc_pct": parsed["escape_vc_pct"],
            "result_file": str(result_file.resolve()),
            "note": "gpu request-reply uses internal uniform random traffic generator" if job["workload"] == "gpu_request_reply" else "",
        }
        rows.append(row)

    with open(CSV_PATH, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(
            f,
            fieldnames=[
                "workload", "structure", "bandwidth", "scenario", "routing_function",
                "near_min_k", "injection_rate", "topk", "size_mib",
                "time_taken", "total_packets", "pkt_lat_avg", "hops_avg",
                "escape_vc_pct", "result_file", "note",
            ],
        )
        writer.writeheader()
        writer.writerows(rows)

    print(f"Wrote CSV: {CSV_PATH}")


if __name__ == "__main__":
    main()
