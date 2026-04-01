#!/usr/bin/env python3
"""
Create directional 2MiB GPU-HBM matrices and compare baseline/fabric routings.

Workloads:
1. Core_to_HBM_2MiB  : Core{0,1} -> HBM{0..7}
2. HBM_to_Core_2MiB  : HBM{0..7} -> Core{0,1}

Environment:
- Structure: B100_Global
- Bandwidth: Sanity_B100
- Injection rate: 0.3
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
MATRIX_DIR = ROOT / "src" / "examples" / "moe" / "B100_Global" / "GPU-HBM"
RESULT_ROOT = ROOT / "results" / "gpu_hbm_directional_2mib_20260331"
CSV_PATH = RESULT_ROOT / "gpu_hbm_directional_2mib.csv"

PORTS_PER_UNIT = 7
STRUCTURES, BANDWIDTHS = load_experiments(str(ROOT / "experiments.csv"))

INJECTION_RATE = 0.3
TOTAL_MIB = 2.0

WORKLOADS = [
    ("Core_to_HBM_2MiB", "core_to_hbm"),
    ("HBM_to_Core_2MiB", "hbm_to_core"),
]

ROUTINGS = [
    ("Baseline", "baseline", "", 0),
    ("Fabric", "min_oblivious", "", 1),
    ("Fabric", "fixed_min", "", 1),
    ("Fabric", "near_min_random", 1, 1),
    ("Fabric", "near_min_random", 2, 1),
]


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


def make_directional_matrix(path: Path, direction: str, total_mib: float):
    cols = ["Core0", "Core1"] + [f"HBM{i}" for i in range(8)]
    rows = cols[:]
    cells = []

    if direction == "core_to_hbm":
        per_cell = total_mib / (2 * 8)
        for src in ("Core0", "Core1"):
            for dst in [f"HBM{i}" for i in range(8)]:
                cells.append((src, dst, per_cell))
    elif direction == "hbm_to_core":
        per_cell = total_mib / (8 * 2)
        for src in [f"HBM{i}" for i in range(8)]:
            for dst in ("Core0", "Core1"):
                cells.append((src, dst, per_cell))
    else:
        raise ValueError(direction)

    table = {r: {c: 0.0 for c in cols} for r in rows}
    for src, dst, val in cells:
        table[src][dst] = val

    lines = []
    lines.append("\tDestination")
    lines.append("Source\t" + "\t".join(cols) + "\t\tRow sum")
    for r in rows:
        vals = [table[r][c] for c in cols]
        lines.append(
            r + "\t" + "\t".join(f"{v:.6f}" for v in vals) + f"\t\t{sum(vals):.6f}"
        )
    col_sums = [sum(table[r][c] for r in rows) for c in cols]
    lines.append("Col sum\t" + "\t".join(f"{v:.6f}" for v in col_sums) + f"\t\t{sum(col_sums):.6f}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


def extract(text: str, pattern: str, cast=float):
    match = re.search(pattern, text, re.S)
    if not match:
        return None
    return cast(match.group(1))


def run_booksim(overrides: dict, result_file: Path, timeout: int = 300):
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


def main():
    RESULT_ROOT.mkdir(parents=True, exist_ok=True)
    MATRIX_DIR.mkdir(parents=True, exist_ok=True)

    common = {}
    common.update(struct_overrides("B100_Global"))
    common.update(bw_overrides("Sanity_B100"))

    matrix_paths = {}
    for label, direction in WORKLOADS:
        matrix_path = MATRIX_DIR / f"custom_{direction}_2MiB"
        make_directional_matrix(matrix_path, direction, TOTAL_MIB)
        matrix_paths[label] = matrix_path

    rows = []
    total = len(WORKLOADS) * len(ROUTINGS)
    idx = 0

    for workload_label, _direction in WORKLOADS:
        matrix_path = matrix_paths[workload_label]
        for scenario, routing, near_min_k, is_fabric in ROUTINGS:
            idx += 1
            routing_label = routing if near_min_k == "" else f"{routing}(k={near_min_k})"
            print(f"[{idx}/{total}] {workload_label} {scenario} {routing_label}")
            overrides = {
                "is_fabric": str(is_fabric),
                "traffic_matrix_file": str(matrix_path.resolve()),
                "moe_total_mb": str(TOTAL_MIB),
                "injection_rate": str(INJECTION_RATE),
                "routing_function": "hybrid",
                "hybrid_routing": routing,
                "sim_type": "moe_accelsim",
                "traffic": "uniform",
                "injection_process": "bernoulli",
            }
            if routing == "near_min_random":
                overrides["near_min_k"] = str(near_min_k)
            overrides.update(common)

            result_file = RESULT_ROOT / workload_label / scenario / f"{routing_label}_ir{INJECTION_RATE}.txt"
            text = run_booksim(overrides, result_file)
            row = {
                "workload": workload_label,
                "matrix_path": str(matrix_path.resolve()),
                "scenario": scenario,
                "routing": routing,
                "near_min_k": near_min_k,
                "injection_rate": INJECTION_RATE,
                "size_mib": TOTAL_MIB,
                "log_path": str(result_file.resolve()),
            }
            row.update(parse_metrics(text))
            rows.append(row)

    fieldnames = [
        "workload",
        "matrix_path",
        "scenario",
        "routing",
        "near_min_k",
        "injection_rate",
        "size_mib",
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
        "log_path",
    ]
    with open(CSV_PATH, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)
    print(f"Wrote {CSV_PATH}")


if __name__ == "__main__":
    main()
