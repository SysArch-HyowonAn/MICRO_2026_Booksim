#!/usr/bin/env python3
"""
Run symmetric GPU-HBM miss-only workloads for 32MiB and 64MiB on the custom
B200-style environment at injection_rate = 1.0.
"""

import csv
import re
import subprocess
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
BOOKSIM = ROOT / "src" / "booksim"
BASE_CONFIG = ROOT / "src" / "examples" / "hbmnet_accelsim_config"
MATRIX_DIR = ROOT / "src" / "examples" / "moe" / "B200_Global" / "GPU-HBM"
RESULT_ROOT = ROOT / "results" / "gpu_hbm_symmetric_b200_custom_sizes_ir1_20260401"
CSV_PATH = RESULT_ROOT / "gpu_hbm_symmetric_b200_custom_sizes_ir1.csv"

INJECTION_RATE = 1.0
SIZES_MIB = [32, 64]

ROUTINGS = [
    ("Baseline", "baseline", "", 0),
    ("Fabric", "min_oblivious", "", 1),
    ("Fabric", "fixed_min", "", 1),
    ("Fabric", "min_adaptive", "", 1),
    ("Fabric", "near_min_random", 1, 1),
    ("Fabric", "near_min_random", 2, 1),
]

COMMON_OVERRIDES = {
    "num_xbars": "2",
    "hbm_per_side": "2",
    "sm_per_xbar": "74",
    "l2_per_hbm": "32",
    "baseline_ratio": "0.0",
    "xbar_xbar_latency": "150",
    "xbar_mc_latency": "150",
    "mc_mc_latency": "150",
    "mc_hbm_latency": "100",
    "xbar_xbar_bandwidth": "28",
    "mc_mc_bandwidth": "10",
    "xbar_mc_bandwidth": "8",
    "mc_hbm_bandwidth": "12",
    "num_vcs": "64",
    "vc_buf_size": "512",
    "wait_for_tail_credit": "0",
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

    lines = ["\tDestination", "Source\t" + "\t".join(cols) + "\t\tRow sum"]
    for r in rows:
        vals = [table[r][c] for c in cols]
        lines.append(
            r + "\t" + "\t".join(f"{v:.6f}" for v in vals) + f"\t\t{sum(vals):.6f}"
        )
    col_sums = [sum(table[r][c] for r in rows) for c in cols]
    lines.append(
        "Col sum\t" + "\t".join(f"{v:.6f}" for v in col_sums) + f"\t\t{sum(col_sums):.6f}"
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


def extract(text: str, pattern: str, cast=float):
    match = re.search(pattern, text, re.S)
    if not match:
        return None
    return cast(match.group(1))


def run_booksim(overrides: dict, result_file: Path, timeout: int = 7200):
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
        "mc_hbm_sat": extract(text, r"\[MC_HBM\] avg_sat=([\d.]+)%"),
        "mc_mc_sat": extract(text, r"Miss link avg saturation:\s*XBAR_XBAR=[\d.]+%\s*XBAR_MC=[\d.]+%\s*MC_MC=([\d.]+)%"),
        "mc_mc_pct": extract(text, r"MC_MC:\s*\d+\s*\(([\d.]+)%\)"),
    }


def main():
    RESULT_ROOT.mkdir(parents=True, exist_ok=True)
    MATRIX_DIR.mkdir(parents=True, exist_ok=True)

    rows = []
    total = len(SIZES_MIB) * len(ROUTINGS)
    idx = 0

    for size_mib in SIZES_MIB:
        matrix_path = MATRIX_DIR / f"custom_core_hbm_symmetric_{size_mib}MiB"
        make_symmetric_matrix(matrix_path, float(size_mib))

        for scenario, routing, near_min_k, is_fabric in ROUTINGS:
            idx += 1
            routing_label = routing if near_min_k == "" else f"{routing}(k={near_min_k})"
            print(f"[{idx}/{total}] Symmetric {size_mib}MiB {scenario} {routing_label}")

            overrides = {
                "is_fabric": str(is_fabric),
                "traffic_matrix_file": str(matrix_path.resolve()),
                "moe_total_mb": str(float(size_mib)),
                "injection_rate": str(INJECTION_RATE),
                "routing_function": "hybrid",
                "hybrid_routing": routing,
                "sim_type": "moe_accelsim",
                "traffic": "uniform",
                "injection_process": "bernoulli",
            }
            if routing == "near_min_random":
                overrides["near_min_k"] = str(near_min_k)
            overrides.update(COMMON_OVERRIDES)

            result_file = RESULT_ROOT / f"{size_mib}MiB" / scenario / f"{routing_label}_ir{INJECTION_RATE}.txt"
            text = run_booksim(overrides, result_file)

            row = {
                "workload": "Core_HBM_Symmetric_B200_Custom",
                "structure": "B200_Global",
                "size_mib": size_mib,
                "scenario": scenario,
                "routing": routing,
                "near_min_k": near_min_k,
                "injection_rate": INJECTION_RATE,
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
                "log_path": str(result_file.resolve()),
            }
            row.update(parse_metrics(text))
            rows.append(row)

    with open(CSV_PATH, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(
            f,
            fieldnames=[
                "workload",
                "structure",
                "size_mib",
                "scenario",
                "routing",
                "near_min_k",
                "injection_rate",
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
                "log_path",
            ],
        )
        writer.writeheader()
        writer.writerows(rows)

    print(f"Wrote {CSV_PATH}")


if __name__ == "__main__":
    main()
