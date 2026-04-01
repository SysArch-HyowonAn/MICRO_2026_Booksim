#!/usr/bin/env python3
"""
Run the requested B200-custom 2MiB / IR=1.0 bundle:
1. Symmetric GPU-HBM miss-only traffic
2. Requested MoE baseline/fabric/offloading traffic
"""

import csv
import re
import subprocess
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
BOOKSIM = ROOT / "src" / "booksim"
BASE_CONFIG = ROOT / "src" / "examples" / "hbmnet_accelsim_config"
RESULT_ROOT = ROOT / "results" / "b200_custom_ir1_2mib_bundle_20260401"
CSV_PATH = RESULT_ROOT / "b200_custom_ir1_2mib_bundle.csv"

GPU_HBM_DIR = ROOT / "src" / "examples" / "moe" / "B200_Global" / "GPU-HBM"
E2E_DIR = ROOT / "src" / "examples" / "moe" / "B200_Global" / "End-to-End"
SOURCE_E2E_DIR = ROOT / "src" / "examples" / "moe" / "B100_Global" / "End-to-End"

INJECTION_RATE = 1.0
TOTAL_MIB = 2.0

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

FABRIC_ROUTINGS = [
    ("min_oblivious", ""),
    ("fixed_min", ""),
    ("min_adaptive", ""),
    ("near_min_random", 1),
    ("near_min_random", 2),
]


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


def run_booksim(overrides: dict, result_file: Path, timeout: int = 1800):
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
    }


def read_total_mb(matrix_path: Path):
    lines = matrix_path.read_text(encoding="utf-8").splitlines()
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
                val = float(stripped)
                new_parts.append(f"{val * ratio:.6f}")
            except ValueError:
                new_parts.append(part)
        out_lines.append("\t".join(new_parts))
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text("\n".join(out_lines) + "\n", encoding="utf-8", newline="\n")


def ensure_b200_e2e_2mib():
    E2E_DIR.mkdir(parents=True, exist_ok=True)
    needed = [
        ("baseline", 1),
        ("baseline", 2),
        ("baseline", 16),
        ("H2H", 1),
        ("H2H", 2),
        ("H2H", 16),
    ]
    for mode, topk in needed:
        dst = E2E_DIR / f"moe_matrix_{mode}_k{topk}_2MiB"
        if dst.exists():
            continue
        src_2mib = SOURCE_E2E_DIR / f"moe_matrix_{mode}_k{topk}_2MiB"
        if src_2mib.exists():
            dst.write_text(src_2mib.read_text(encoding="utf-8"), encoding="utf-8", newline="\n")
            continue
        src_8mib = SOURCE_E2E_DIR / f"moe_matrix_{mode}_k{topk}_8MiB"
        if src_8mib.exists():
            scale_matrix_file(src_8mib, dst, 0.25)
            continue
        src_16mib = SOURCE_E2E_DIR / f"moe_matrix_{mode}_k{topk}_16MiB"
        if src_16mib.exists():
            scale_matrix_file(src_16mib, dst, 0.125)
            continue
        raise FileNotFoundError(f"No source matrix found for {mode} k={topk}")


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


def symmetric_jobs():
    jobs = []
    for scenario, routing, near_min_k, is_fabric in [
        ("Baseline", "baseline", "", 0),
        ("Fabric", "min_oblivious", "", 1),
        ("Fabric", "fixed_min", "", 1),
        ("Fabric", "min_adaptive", "", 1),
        ("Fabric", "near_min_random", 1, 1),
        ("Fabric", "near_min_random", 2, 1),
    ]:
        jobs.append({
            "workload": "symmetric",
            "scenario": scenario,
            "routing": routing,
            "near_min_k": near_min_k,
            "is_fabric": is_fabric,
        })
    return jobs


def moe_jobs():
    jobs = []
    for topk in (1, 2, 16):
        jobs.append({
            "workload": "moe",
            "scenario": "MoE_Baseline",
            "routing": "baseline",
            "near_min_k": "",
            "is_fabric": 0,
            "matrix_mode": "baseline",
            "topk": topk,
        })
    for routing, near_min_k in FABRIC_ROUTINGS:
        for topk in (1, 2, 16):
            jobs.append({
                "workload": "moe",
                "scenario": "MoE_Fabric",
                "routing": routing,
                "near_min_k": near_min_k,
                "is_fabric": 1,
                "matrix_mode": "baseline",
                "topk": topk,
            })
            jobs.append({
                "workload": "moe",
                "scenario": "MoE_Offloading",
                "routing": routing,
                "near_min_k": near_min_k,
                "is_fabric": 1,
                "matrix_mode": "H2H",
                "topk": topk,
            })
    return jobs


def main():
    RESULT_ROOT.mkdir(parents=True, exist_ok=True)
    GPU_HBM_DIR.mkdir(parents=True, exist_ok=True)
    ensure_b200_e2e_2mib()

    symmetric_matrix = GPU_HBM_DIR / "custom_core_hbm_symmetric_2MiB"
    make_symmetric_matrix(symmetric_matrix, TOTAL_MIB)

    jobs = symmetric_jobs() + moe_jobs()
    rows = []

    for idx, job in enumerate(jobs, 1):
        routing_label = job["routing"] if job["near_min_k"] == "" else f"{job['routing']}(k={job['near_min_k']})"
        print(f"[{idx}/{len(jobs)}] {job['scenario']} {routing_label}")

        overrides = {
            "is_fabric": str(job["is_fabric"]),
            "injection_rate": str(INJECTION_RATE),
            "routing_function": "hybrid",
            "hybrid_routing": job["routing"],
            "sim_type": "moe_accelsim",
            "traffic": "uniform",
            "injection_process": "bernoulli",
        }
        if job["routing"] == "near_min_random":
            overrides["near_min_k"] = str(job["near_min_k"])
        overrides.update(COMMON_OVERRIDES)

        if job["workload"] == "symmetric":
            matrix_path = symmetric_matrix
        else:
            matrix_path = E2E_DIR / f"moe_matrix_{job['matrix_mode']}_k{job['topk']}_2MiB"
        overrides["traffic_matrix_file"] = str(matrix_path.resolve())
        overrides["moe_total_mb"] = str(read_total_mb(matrix_path))

        if job["workload"] == "symmetric":
            result_file = RESULT_ROOT / "symmetric" / f"{routing_label}_ir1.0.txt"
        else:
            result_file = RESULT_ROOT / job["scenario"] / f"{routing_label}_k{job['topk']}_ir1.0.txt"

        text = run_booksim(overrides, result_file)

        row = {
            "workload": job["workload"],
            "scenario": job["scenario"],
            "routing": job["routing"],
            "near_min_k": job["near_min_k"],
            "topk": job.get("topk", ""),
            "matrix_mode": job.get("matrix_mode", ""),
            "size_mib": TOTAL_MIB,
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
                "scenario",
                "routing",
                "near_min_k",
                "topk",
                "matrix_mode",
                "size_mib",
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
