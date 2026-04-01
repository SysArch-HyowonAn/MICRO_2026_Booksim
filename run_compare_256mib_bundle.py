#!/usr/bin/env python3
"""
Run two experiment bundles and collect them into one comparison CSV.

Bundle A: symmetric Core<->HBM GPU-HBM, 256MiB, ir=0.6
Bundle B: prior requested_20260331 MoE experiments (excluding GPU_RR),
          rerun at 256MiB using the same scenario/routing combinations.
"""

import csv
import re
import subprocess
import tempfile
from pathlib import Path

from experiments_loader import load_experiments

ROOT = Path(__file__).resolve().parent
BOOKSIM = ROOT / "src" / "booksim"
BASE_CONFIG = ROOT / "src" / "examples" / "hbmnet_accelsim_config"
END_TO_END_DIR = ROOT / "src" / "examples" / "moe" / "B100_Global" / "End-to-End"
GPU_HBM_DIR = ROOT / "src" / "examples" / "moe" / "B100_Global" / "GPU-HBM"
RESULT_ROOT = ROOT / "results" / "compare_256mib_bundle_20260401"
CSV_PATH = RESULT_ROOT / "compare_256mib_bundle.csv"

PORTS_PER_UNIT = 7
STRUCTURES, BANDWIDTHS = load_experiments(str(ROOT / "experiments.csv"))


def struct_overrides(name: str):
    s = STRUCTURES[name]
    return {
        "num_xbars": str(s["num_xbars"]),
        "hbm_per_side": str(s["hbm_per_side"]),
        "sm_per_xbar": str(s["sm_per_xbar"]),
    }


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


def generate_config(overrides: dict, output_path: Path):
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


def extract(text: str, pattern: str, cast=float):
    m = re.search(pattern, text, re.S)
    return cast(m.group(1)) if m else None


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
    }


def load_existing_metrics(result_file: Path):
    if not result_file.exists():
        return None
    text = result_file.read_text(encoding="utf-8", errors="ignore")
    metrics = parse_metrics(text)
    if metrics["time_taken"] is None:
        return None
    return text, metrics


def read_total_mb(matrix_path: Path):
    lines = matrix_path.read_text(encoding="utf-8").splitlines()
    for line in reversed(lines):
        stripped = line.strip()
        if not stripped:
            continue
        if "sum" in stripped.lower():
            for part in reversed(stripped.split("\t")):
                try:
                    return float(part.strip())
                except ValueError:
                    continue
    raise ValueError(f"Could not parse total MB from {matrix_path}")


def make_symmetric_gpu_hbm_matrix(path: Path, total_mib: float):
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
    lines = ["\tDestination", "Source\t" + "\t".join(cols) + "\t\tRow sum"]
    for r in rows:
        vals = [table[r][c] for c in cols]
        lines.append(r + "\t" + "\t".join(f"{v:.6f}" for v in vals) + f"\t\t{sum(vals):.6f}")
    col_sums = [sum(table[r][c] for r in rows) for c in cols]
    lines.append("Col sum\t" + "\t".join(f"{v:.6f}" for v in col_sums) + f"\t\t{sum(col_sums):.6f}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


def build_jobs():
    common = {}
    common.update(struct_overrides("B100_Global"))
    common.update(bw_overrides("Sanity_B100"))

    jobs = []

    # Bundle A: symmetric GPU-HBM 256MiB ir=0.6
    sym_matrix = GPU_HBM_DIR / "custom_core_hbm_symmetric_256MiB"
    make_symmetric_gpu_hbm_matrix(sym_matrix, 256.0)
    for scenario, routing, near_min_k, is_fabric in [
        ("Baseline", "baseline", "", 0),
        ("Fabric", "min_oblivious", "", 1),
        ("Fabric", "min_adaptive", "", 1),
        ("Fabric", "fixed_min", "", 1),
        ("Fabric", "near_min_random", 1, 1),
        ("Fabric", "near_min_random", 2, 1),
    ]:
        jobs.append({
            "bundle": "gpu_hbm_symmetric",
            "workload": "Core_HBM_Symmetric_256MiB",
            "scenario": scenario,
            "routing": routing,
            "near_min_k": near_min_k,
            "is_fabric": is_fabric,
            "injection_rate": 0.6,
            "size_mib": 256,
            "matrix_path": sym_matrix,
            "topk": "",
            "timeout": 7200,
            "overrides": dict(common),
        })

    # Bundle B: requested_20260331 MoE combos at 256MiB, excluding GPU_RR
    for topk in (2, 16):
        jobs.append({
            "bundle": "requested_moe",
            "workload": "requested_moe",
            "scenario": "Baseline",
            "routing": "baseline",
            "near_min_k": "",
            "is_fabric": 0,
            "injection_rate": 0.3,
            "size_mib": 256,
            "matrix_path": END_TO_END_DIR / f"moe_matrix_baseline_k{topk}_256MiB",
            "matrix_mode": "baseline",
            "topk": topk,
            "timeout": 7200,
            "overrides": dict(common),
        })

    for scenario, mode, ir in (
        ("Fabric", "baseline", 0.3),
        ("Offloading", "H2H", 1.0),
    ):
        for routing, near_min_k in (
            ("min_oblivious", ""),
            ("fixed_min", ""),
            ("near_min_random", 1),
            ("near_min_random", 2),
        ):
            for topk in (2, 16):
                jobs.append({
                    "bundle": "requested_moe",
                    "workload": "requested_moe",
                    "scenario": scenario,
                    "routing": routing,
                    "near_min_k": near_min_k,
                    "is_fabric": 1,
                    "injection_rate": ir,
                    "size_mib": 256,
                    "matrix_path": END_TO_END_DIR / f"moe_matrix_{mode}_k{topk}_256MiB",
                    "matrix_mode": mode,
                    "topk": topk,
                    "timeout": 7200,
                    "overrides": dict(common),
                })
    return jobs


def main():
    RESULT_ROOT.mkdir(parents=True, exist_ok=True)
    jobs = build_jobs()
    rows = []
    total = len(jobs)

    for idx, job in enumerate(jobs, 1):
        routing_label = job["routing"] if job["near_min_k"] == "" else f"{job['routing']}(k={job['near_min_k']})"
        print(f"[{idx}/{total}] {job['bundle']} {job['scenario']} {routing_label}")
        total_mb = read_total_mb(job["matrix_path"])
        overrides = {
            "is_fabric": str(job["is_fabric"]),
            "traffic_matrix_file": str(job["matrix_path"].resolve()),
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

        result_dir = RESULT_ROOT / job["bundle"] / job["workload"] / job["scenario"]
        if job["topk"] != "":
            result_file = result_dir / f"{routing_label}_k{job['topk']}_{job['size_mib']}MiB_ir{job['injection_rate']}.txt"
        else:
            result_file = result_dir / f"{routing_label}_{job['size_mib']}MiB_ir{job['injection_rate']}.txt"

        existing = load_existing_metrics(result_file)
        if existing is not None:
            print(f"  -> reusing {result_file.name}")
            text, metrics = existing
        else:
            text = run_booksim(overrides, result_file, job["timeout"])
            metrics = parse_metrics(text)
        row = {
            "bundle": job["bundle"],
            "workload": job["workload"],
            "structure": "B100_Global",
            "bandwidth": "Sanity_B100",
            "scenario": job["scenario"],
            "routing": job["routing"],
            "near_min_k": job["near_min_k"],
            "injection_rate": job["injection_rate"],
            "size_mib": job["size_mib"],
            "topk": job["topk"],
            "matrix_path": str(job["matrix_path"].resolve()),
            "log_path": str(result_file.resolve()),
        }
        row.update(metrics)
        rows.append(row)

    fieldnames = [
        "bundle", "workload", "structure", "bandwidth", "scenario", "routing",
        "near_min_k", "injection_rate", "size_mib", "topk", "time_taken",
        "total_packets", "pkt_lat_avg", "pkt_lat_max", "net_lat_avg",
        "hops_avg", "escape_vc_pct", "xbar_xbar_sat", "xbar_mc_sat",
        "mc_hbm_sat", "mc_mc_sat", "mc_mc_pct", "matrix_path", "log_path",
    ]
    with open(CSV_PATH, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)
    print(f"Wrote {CSV_PATH}")


if __name__ == "__main__":
    main()
