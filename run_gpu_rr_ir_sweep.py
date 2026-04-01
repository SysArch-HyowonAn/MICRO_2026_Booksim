#!/usr/bin/env python3
"""
Run GPU request-reply injection-rate sweeps for B100_Global / Sanity_B100.

This workload is synthetic request-reply traffic (traffic=gpu, use_read_write=1),
so it does not use a MoE matrix file or MiB-sized chunk directly.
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
RESULT_ROOT = ROOT / "results" / "gpu_rr_ir_sweep_20260331"
CSV_PATH = RESULT_ROOT / "gpu_rr_ir_sweep.csv"

PORTS_PER_UNIT = 7
STRUCTURES, BANDWIDTHS = load_experiments(str(ROOT / "experiments.csv"))

RATES = [0.3, 0.5, 0.7, 1.0]
ROUTINGS = [
    ("min_oblivious", ""),
    ("fixed_min", ""),
    ("near_min_random", 1),
    ("near_min_random", 2),
]
SCENARIOS = [
    ("GPU_RR_Baseline", 0),
    ("GPU_RR_Fabric", 1),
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


def extract(text: str, pattern: str, cast=float):
    match = re.search(pattern, text)
    if not match:
        return None
    return cast(match.group(1))


def run_booksim(overrides: dict, result_file: Path, timeout: int = 1800):
    result_file.parent.mkdir(parents=True, exist_ok=True)
    if result_file.exists():
        existing = result_file.read_text(encoding="utf-8")
        if "Time taken is" in existing or "Assertion" in existing:
            return existing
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
    except subprocess.TimeoutExpired as exc:
        text = (exc.stdout or "") + (exc.stderr or "") + f"\nTIMEOUT after {timeout} seconds\n"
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
        "pkt_lat_max": extract(text, r"Packet latency average.*?\n.*?maximum\s*=\s*(\d+)", int),
        "hops_avg": extract(text, r"Hops average\s*=\s*([\d.]+)"),
        "inject_pkt_rate_avg": extract(text, r"Injected packet rate average\s*=\s*([\d.]+)"),
        "accept_pkt_rate_avg": extract(text, r"Accepted packet rate average\s*=\s*([\d.]+)"),
        "xbar_xbar_sat": extract(text, r"Miss link avg saturation:\s*XBAR_XBAR=([\d.]+)%"),
        "xbar_mc_sat": extract(text, r"Miss link avg saturation:\s*XBAR_XBAR=[\d.]+%\s*XBAR_MC=([\d.]+)%"),
        "mc_mc_sat": extract(text, r"Miss link avg saturation:\s*XBAR_XBAR=[\d.]+%\s*XBAR_MC=[\d.]+%\s*MC_MC=([\d.]+)%"),
        "mc_mc_pct": extract(text, r"MC_MC:\s*\d+\s*\(([\d.]+)%\)"),
    }


def main():
    RESULT_ROOT.mkdir(parents=True, exist_ok=True)
    common = {}
    common.update(struct_overrides("B100_Global"))
    common.update(bw_overrides("Sanity_B100"))

    rows = []
    total = len(SCENARIOS) * len(ROUTINGS) * len(RATES)
    idx = 0

    for scenario, is_fabric in SCENARIOS:
        for routing, near_min_k in ROUTINGS:
            for rate in RATES:
                idx += 1
                routing_label = routing if near_min_k == "" else f"{routing}(k={near_min_k})"
                print(f"[{idx}/{total}] {scenario} {routing_label} ir={rate}")
                overrides = {
                    "is_fabric": str(is_fabric),
                    "injection_rate": str(rate),
                    "routing_function": "hybrid",
                    "hybrid_routing": routing,
                    "sim_type": "latency",
                    "traffic": "gpu",
                    "injection_process": "gpu_bernoulli",
                    "use_read_write": "1",
                    "baseline_ratio": "0.0",
                }
                if routing == "near_min_random":
                    overrides["near_min_k"] = str(near_min_k)
                overrides.update(common)

                result_file = RESULT_ROOT / scenario / f"{routing_label}_ir{rate}.txt"
                text = run_booksim(overrides, result_file)
                metrics = parse_metrics(text)
                row = {
                    "scenario": scenario,
                    "routing": routing,
                    "near_min_k": near_min_k,
                    "injection_rate": rate,
                    "size_mib": "",
                    "notes": "synthetic_gpu_request_reply_no_chunk_size",
                    "log_path": str(result_file.resolve()),
                }
                row.update(metrics)
                rows.append(row)

    fieldnames = [
        "scenario",
        "routing",
        "near_min_k",
        "injection_rate",
        "size_mib",
        "notes",
        "time_taken",
        "total_packets",
        "pkt_lat_avg",
        "pkt_lat_max",
        "hops_avg",
        "inject_pkt_rate_avg",
        "accept_pkt_rate_avg",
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
