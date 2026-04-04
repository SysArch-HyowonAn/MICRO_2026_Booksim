#!/usr/bin/env python3
from __future__ import annotations

import argparse
import csv
import os
import re
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from threading import Event, Lock, Thread

from experiments_loader import load_experiments


PORTS_PER_UNIT = 7
HERE = Path(__file__).resolve().parent
STRUCTURES, BANDWIDTHS = load_experiments(str(HERE / "experiments.csv"))
BASE_CONFIG = HERE / "src" / "examples" / "hbmnet_accelsim_config"
BOOKSIM_BIN = HERE / "src" / "booksim"
SWEEP_SH = HERE / "utils" / "sweep.sh"
RESULTS_ROOT = HERE / "results"

STRUCTURE_TO_BW = {
    "B100_Global": "Final",
    "B100_Core_Rotate": "Final_Rotate",
    "Rubin_Ultra": "Final_Rubin",
}

BANDWIDTH_ALIASES = {
    "Final": "B200+HBM3e",
    "Final_Rotate": "B200+HBM3e",
    "Final_Rubin": "Rubin_Ultra+HBM4",
}

SCENARIOS = {
    "GPU-HBM": {
        "traffic": "gpu",
        "injection_process": "gpu_bernoulli",
        "overrides": {"remote_only": "0", "use_read_write": "1"},
    },
    "Remote": {
        "traffic": "gpu",
        "injection_process": "gpu_bernoulli",
        "overrides": {"remote_only": "1", "use_read_write": "1"},
    },
    "All": {
        "traffic": "hbmnet_all",
        "injection_process": "bernoulli",
        "overrides": {"use_read_write": "1"},
    },
}


@dataclass(frozen=True)
class Experiment:
    structure: str
    bandwidth: str
    scenario: str
    routing: str
    hybrid_routing: str
    near_min_k: int | None
    is_fabric: int


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run adaptive latency-mode sweeps across HBMNet scenarios.")
    parser.add_argument(
        "--structures",
        nargs="*",
        default=["B100_Global", "B100_Core_Rotate", "Rubin_Ultra"],
        choices=list(STRUCTURES.keys()),
    )
    parser.add_argument(
        "--routings",
        nargs="*",
        default=["baseline", "min_oblivious", "fixed_min", "min_adaptive", "near_min_random_1", "near_min_random_2"],
        choices=["baseline", "min_oblivious", "fixed_min", "min_adaptive", "near_min_random_1", "near_min_random_2"],
    )
    parser.add_argument("--scenarios", nargs="*", default=list(SCENARIOS.keys()), choices=list(SCENARIOS.keys()))
    parser.add_argument("--workers", type=int, default=min(10, os.cpu_count() or 10))
    parser.add_argument("--timeout", type=int, default=0, help="Optional timeout per experiment in seconds (0 disables).")
    parser.add_argument("--results-tag", default="")
    parser.add_argument("--resume-dir", type=Path, default=None)
    parser.add_argument("--heartbeat-secs", type=int, default=600)
    parser.add_argument("--status-history-secs", type=int, default=3600)
    parser.add_argument("--skip-existing", action="store_true")
    parser.add_argument("--dry-run", action="store_true")

    parser.add_argument("--initial-step", default="0.05")
    parser.add_argument("--minimum-step", default="0.001")
    parser.add_argument("--zero-load-inj", default="0.0025")
    parser.add_argument("--no-backtrack", action="store_true")
    parser.add_argument("--no-addint", action="store_true")

    parser.add_argument("--latency-thres", type=int, default=30000)
    parser.add_argument("--sample-period", type=int, default=None)
    parser.add_argument("--warmup-periods", type=int, default=None)
    parser.add_argument("--max-samples", type=int, default=None)

    parser.add_argument("--xbar-xbar-bandwidth", type=int, default=32)
    parser.add_argument("--xbar-hbm-bandwidth", type=int, default=10)
    parser.add_argument("--xbar-mc-bandwidth", type=int, default=18)
    parser.add_argument("--mc-hbm-bandwidth", type=int, default=24)
    parser.add_argument("--mc-mc-bandwidth", type=int, default=12)
    parser.add_argument("--vc-buf-size", type=int, default=384)
    parser.add_argument("--rotate-xbar-xbar-bandwidth", type=int, default=28)
    return parser.parse_args()


def result_root(tag: str) -> Path:
    suffix = datetime.now().strftime("%Y%m%d_%H%M%S")
    name = "latency_desc_scenarios"
    if tag:
        name += f"_{tag}"
    name += f"_{suffix}"
    return RESULTS_ROOT / name


def routing_overrides(hybrid_routing: str, is_fabric: int, near_min_k: int | None = None) -> dict[str, str]:
    overrides = {
        "routing_function": "hybrid",
        "hybrid_routing": hybrid_routing,
        "is_fabric": str(is_fabric),
    }
    if near_min_k is not None:
        overrides["near_min_k"] = str(near_min_k)
    return overrides


def structure_overrides(name: str) -> dict[str, str]:
    s = STRUCTURES[name]
    return {
        "num_xbars": str(s["num_xbars"]),
        "hbm_per_side": str(s["hbm_per_side"]),
        "sm_per_xbar": str(s["sm_per_xbar"]),
    }


def bandwidth_overrides(name: str) -> dict[str, str]:
    resolved_name = name if name in BANDWIDTHS else BANDWIDTH_ALIASES.get(name, name)
    bw = BANDWIDTHS[resolved_name]
    return {
        "l2_per_hbm": str(bw["l2_per_hbm"]),
        "xbar_xbar_bandwidth": str(round(bw["gpu_gpu"] * PORTS_PER_UNIT)),
        "xbar_hbm_bandwidth": str(round(bw["gpu_hbm"] * PORTS_PER_UNIT)),
        "xbar_mc_bandwidth": str(round(bw["gpu_hbm"] * PORTS_PER_UNIT)),
        "mc_hbm_bandwidth": str(round(bw["tsv"] * PORTS_PER_UNIT)),
        "mc_mc_bandwidth": str(round(bw["hbm_hbm"] * PORTS_PER_UNIT)),
    }


def expected_csv(run_dir: Path, exp: Experiment) -> Path:
    return run_dir / exp.scenario / exp.structure / exp.bandwidth / exp.routing / "latency_sweep.csv"


def expected_sweep_log(run_dir: Path, exp: Experiment) -> Path:
    return run_dir / exp.scenario / exp.structure / exp.bandwidth / exp.routing / "sweep.txt"


def write_config(base_path: Path, overrides: dict[str, str], output_path: Path) -> None:
    lines = base_path.read_text(encoding="utf-8").splitlines(keepends=True)
    result: list[str] = []
    written: set[str] = set()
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


def run_sweep(config_path: Path, sweep_out_path: Path, args: argparse.Namespace) -> dict[str, object]:
    env = os.environ.copy()
    env["initial_step"] = str(args.initial_step)
    env["minimum_step"] = str(args.minimum_step)
    env["zero_load_inj"] = str(args.zero_load_inj)
    env["no_backtrack"] = "1" if args.no_backtrack else "0"
    env["no_addint"] = "1" if args.no_addint else "0"

    started = time.time()
    try:
        proc = subprocess.run(
            ["sh", str(SWEEP_SH), str(BOOKSIM_BIN), str(config_path)],
            cwd=str(HERE),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=(None if args.timeout <= 0 else args.timeout),
            env=env,
            check=False,
        )
        output = proc.stdout
        runtime_sec = round(time.time() - started, 3)
        sweep_out_path.write_text(output, encoding="utf-8", newline="\n")
        ok = "SWEEP: Parameter sweep complete." in output
        return {
            "status": "ok" if ok else "error",
            "error": "" if ok else "sweep.sh did not complete successfully",
            "runtime_sec": runtime_sec,
            "output": output,
        }
    except subprocess.TimeoutExpired as exc:
        output = (exc.stdout or "") + (exc.stderr or "")
        sweep_out_path.write_text(output, encoding="utf-8", newline="\n")
        return {
            "status": "timeout",
            "error": f"timed out after {args.timeout}s",
            "runtime_sec": round(time.time() - started, 3),
            "output": output,
        }


def parse_sweep_file(filepath: Path) -> list[tuple[float, float, float, int]]:
    content = filepath.read_text(encoding="utf-8", errors="replace")
    blocks = re.split(r"OVERRIDE Parameter: injection_rate=", content)[1:]
    rows: list[tuple[float, float, float, int]] = []

    for block in blocks:
        if "SWEEP: Simulation run succeeded." not in block:
            continue
        lines = block.splitlines()
        try:
            inj = float(lines[0].strip())
        except Exception:
            continue

        lats = re.findall(r"Packet latency average = ([0-9eE+.\-]+)", block)
        accs = re.findall(r"Accepted packet rate average = ([0-9eE+.\-]+)", block)
        times = re.findall(r"Time taken is (\d+) cycles", block)
        if lats and accs and times:
            rows.append((inj, float(lats[-1]), float(accs[-1]), int(times[-1])))

    rows.sort(key=lambda x: x[0])
    dedup: dict[float, tuple[float, int]] = {}
    for inj, lat, acc, cycles in rows:
        dedup[inj] = (lat, acc, cycles)
    return [(inj,) + vals for inj, vals in sorted(dedup.items())]


def parse_saturation_throughput(sweep_text: str) -> str:
    match = re.search(r"SWEEP: Saturation throughput: ([0-9eE+.\-]+)", sweep_text)
    return match.group(1) if match else ""


def read_existing_csv(path: Path) -> list[dict[str, object]]:
    with path.open(newline="", encoding="utf-8") as f:
        return list(csv.DictReader(f))


def write_experiment_csv(path: Path, rows: list[dict[str, object]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fieldnames = [
        "structure",
        "bandwidth",
        "scenario",
        "routing",
        "injection_rate",
        "accepted_rate",
        "latency",
        "time_cycles",
        "status",
        "note",
        "error",
        "config_path",
        "sweep_log_path",
        "saturation_throughput",
        "runtime_sec",
    ]
    with path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)


def run_experiment(
    exp: Experiment,
    run_dir: Path,
    args: argparse.Namespace,
    bandwidth_override: dict[str, str],
) -> tuple[list[dict[str, object]], dict[str, object]]:
    csv_path = expected_csv(run_dir, exp)
    sweep_path = expected_sweep_log(run_dir, exp)
    out_dir = csv_path.parent
    cfg_dir = out_dir / "configs"
    cfg_dir.mkdir(parents=True, exist_ok=True)

    if args.skip_existing and csv_path.exists():
        rows = read_existing_csv(csv_path)
        return rows, {
            "structure": exp.structure,
            "bandwidth": exp.bandwidth,
            "scenario": exp.scenario,
            "routing": exp.routing,
            "status": "skipped_existing",
            "rows": len(rows),
            "runtime_sec": "",
            "error": "",
            "config_path": str(cfg_dir / "sweep_base.cfg"),
            "sweep_log_path": str(sweep_path),
        }

    base_overrides: dict[str, str] = {}
    base_overrides.update(structure_overrides(exp.structure))
    base_overrides.update(bandwidth_overrides(exp.bandwidth))
    base_overrides.update(routing_overrides(exp.hybrid_routing, exp.is_fabric, exp.near_min_k))
    base_overrides.update(
        {
            "sim_type": "latency",
            "baseline_ratio": "0.0",
            "latency_thres": str(args.latency_thres),
            "traffic": SCENARIOS[exp.scenario]["traffic"],
            "injection_process": SCENARIOS[exp.scenario]["injection_process"],
        }
    )
    base_overrides.update(bandwidth_override)
    base_overrides.update(SCENARIOS[exp.scenario]["overrides"])

    if args.sample_period is not None:
        base_overrides["sample_period"] = str(args.sample_period)
    if args.warmup_periods is not None:
        base_overrides["warmup_periods"] = str(args.warmup_periods)
    if args.max_samples is not None:
        base_overrides["max_samples"] = str(args.max_samples)

    cfg_path = cfg_dir / "sweep_base.cfg"
    write_config(BASE_CONFIG, base_overrides, cfg_path)

    sweep_res = run_sweep(cfg_path, sweep_path, args)
    saturation = parse_saturation_throughput(str(sweep_res.get("output", "")))

    parsed_rows = parse_sweep_file(sweep_path) if sweep_path.exists() else []
    results: list[dict[str, object]] = []
    for inj, lat, acc, cycles in parsed_rows:
        results.append(
            {
                "structure": exp.structure,
                "bandwidth": exp.bandwidth,
                "scenario": exp.scenario,
                "routing": exp.routing,
                "injection_rate": inj,
                "accepted_rate": acc,
                "latency": lat,
                "time_cycles": cycles,
                "status": "ok",
                "note": "",
                "error": "",
                "config_path": str(cfg_path),
                "sweep_log_path": str(sweep_path),
                "saturation_throughput": saturation,
                "runtime_sec": sweep_res.get("runtime_sec", ""),
            }
        )

    if sweep_res["status"] != "ok":
        status = sweep_res["status"]
        note = "unstable_or_incomplete_sweep" if status == "error" else "timeout"
        results.append(
            {
                "structure": exp.structure,
                "bandwidth": exp.bandwidth,
                "scenario": exp.scenario,
                "routing": exp.routing,
                "injection_rate": "",
                "accepted_rate": "",
                "latency": "",
                "time_cycles": "",
                "status": status,
                "note": note,
                "error": sweep_res["error"],
                "config_path": str(cfg_path),
                "sweep_log_path": str(sweep_path),
                "saturation_throughput": saturation,
                "runtime_sec": sweep_res.get("runtime_sec", ""),
            }
        )

    write_experiment_csv(csv_path, results)

    exp_status = {
        "structure": exp.structure,
        "bandwidth": exp.bandwidth,
        "scenario": exp.scenario,
        "routing": exp.routing,
        "status": sweep_res["status"],
        "rows": len(parsed_rows),
        "runtime_sec": sweep_res.get("runtime_sec", ""),
        "error": sweep_res.get("error", ""),
        "config_path": str(cfg_path),
        "sweep_log_path": str(sweep_path),
    }
    return results, exp_status


def write_summary(run_dir: Path, rows: list[dict[str, object]]) -> None:
    path = run_dir / "summary_all.csv"
    fieldnames = [
        "structure",
        "bandwidth",
        "scenario",
        "routing",
        "injection_rate",
        "accepted_rate",
        "latency",
        "time_cycles",
        "status",
        "note",
        "error",
        "config_path",
        "sweep_log_path",
        "saturation_throughput",
        "runtime_sec",
    ]
    sortable = [
        r for r in rows if r.get("injection_rate", "") not in ("", None)
    ]
    sorted_rows = sorted(
        sortable,
        key=lambda r: (r["structure"], r["scenario"], r["routing"], -float(r["injection_rate"])),
    )
    with path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(sorted_rows)


def write_experiment_status(run_dir: Path, experiments_done: list[dict[str, object]]) -> None:
    path = run_dir / "experiment_status.csv"
    fieldnames = [
        "structure",
        "bandwidth",
        "scenario",
        "routing",
        "status",
        "rows",
        "runtime_sec",
        "error",
        "config_path",
        "sweep_log_path",
    ]
    with path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(
            sorted(
                experiments_done,
                key=lambda r: (r["structure"], r["scenario"], r["routing"]),
            )
        )


def write_heartbeat(run_dir: Path, rows: list[dict[str, object]], experiments_done: list[dict[str, object]], total_experiments: int, active_experiments: int, started_at: float) -> None:
    status_counts: dict[str, int] = {}
    for row in experiments_done:
        status = str(row.get("status", "unknown"))
        status_counts[status] = status_counts.get(status, 0) + 1
    lines = [
        f"timestamp={datetime.now().isoformat(timespec='seconds')}",
        f"elapsed_sec={time.time() - started_at:.1f}",
        f"completed_experiments={len(experiments_done)}",
        f"total_experiments={total_experiments}",
        f"running_experiments={active_experiments}",
        f"remaining_experiments={max(0, total_experiments - len(experiments_done) - active_experiments)}",
        f"completed_rows={len([r for r in rows if r.get('injection_rate', '') not in ('', None)])}",
    ]
    for key in sorted(status_counts):
        lines.append(f"{key}={status_counts[key]}")
    (run_dir / "progress_heartbeat.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")


def append_status_history(run_dir: Path, rows: list[dict[str, object]], experiments_done: list[dict[str, object]], total_experiments: int, active_experiments: int, started_at: float) -> None:
    status_counts: dict[str, int] = {}
    for row in experiments_done:
        status = str(row.get("status", "unknown"))
        status_counts[status] = status_counts.get(status, 0) + 1
    path = run_dir / "status_history.csv"
    fieldnames = [
        "timestamp",
        "elapsed_sec",
        "total_experiments",
        "completed_experiments",
        "running_experiments",
        "remaining_experiments",
        "completed_rows",
        "ok",
        "error",
        "timeout",
        "skipped_existing",
    ]
    with path.open("a", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        if path.stat().st_size == 0:
            writer.writeheader()
        writer.writerow(
            {
                "timestamp": datetime.now().isoformat(timespec="seconds"),
                "elapsed_sec": f"{time.time() - started_at:.1f}",
                "total_experiments": total_experiments,
                "completed_experiments": len(experiments_done),
                "running_experiments": active_experiments,
                "remaining_experiments": max(0, total_experiments - len(experiments_done) - active_experiments),
                "completed_rows": len([r for r in rows if r.get("injection_rate", "") not in ("", None)]),
                "ok": status_counts.get("ok", 0),
                "error": status_counts.get("error", 0),
                "timeout": status_counts.get("timeout", 0),
                "skipped_existing": status_counts.get("skipped_existing", 0),
            }
        )


def monitor_progress(
    run_dir: Path,
    rows: list[dict[str, object]],
    experiments_done: list[dict[str, object]],
    state_lock: Lock,
    active_state: dict[str, int],
    total_experiments: int,
    started_at: float,
    heartbeat_secs: int,
    status_history_secs: int,
    stop_event: Event,
) -> None:
    next_heartbeat = 0.0
    next_history = 0.0
    while not stop_event.wait(timeout=1.0):
        now = time.time()
        with state_lock:
            rows_snapshot = list(rows)
            exp_snapshot = list(experiments_done)
            active_experiments = active_state["count"]
        if now >= next_heartbeat:
            write_heartbeat(run_dir, rows_snapshot, exp_snapshot, total_experiments, active_experiments, started_at)
            next_heartbeat = now + heartbeat_secs
        if now >= next_history:
            append_status_history(run_dir, rows_snapshot, exp_snapshot, total_experiments, active_experiments, started_at)
            next_history = now + status_history_secs


def main() -> int:
    args = parse_args()
    run_dir = args.resume_dir.resolve() if args.resume_dir else result_root(args.results_tag)
    run_dir.mkdir(parents=True, exist_ok=True)

    experiments: list[Experiment] = []
    for structure in args.structures:
        bw = STRUCTURE_TO_BW[structure]
        for routing in args.routings:
            is_fabric = 0 if routing == "baseline" else 1
            hybrid_routing = routing
            near_min_k: int | None = None
            if routing.startswith("near_min_random_"):
                hybrid_routing = "near_min_random"
                near_min_k = int(routing.rsplit("_", 1)[1])
            for scenario in args.scenarios:
                experiments.append(Experiment(structure, bw, scenario, routing, hybrid_routing, near_min_k, is_fabric))

    manifest_path = run_dir / "manifest.csv"
    with manifest_path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(
            f,
            fieldnames=["structure", "bandwidth", "scenario", "routing", "hybrid_routing", "near_min_k", "is_fabric"],
        )
        writer.writeheader()
        for exp in experiments:
            writer.writerow(exp.__dict__)

    if args.dry_run:
        for exp in experiments:
            print(exp)
        print(f"run_dir={run_dir}")
        return 0

    if not BOOKSIM_BIN.exists():
        raise SystemExit(f"Missing booksim binary: {BOOKSIM_BIN}")
    if not SWEEP_SH.exists():
        raise SystemExit(f"Missing sweep script: {SWEEP_SH}")

    bandwidth_override = {
        "xbar_xbar_bandwidth": str(args.xbar_xbar_bandwidth),
        "xbar_hbm_bandwidth": str(args.xbar_hbm_bandwidth),
        "xbar_mc_bandwidth": str(args.xbar_mc_bandwidth),
        "mc_hbm_bandwidth": str(args.mc_hbm_bandwidth),
        "mc_mc_bandwidth": str(args.mc_mc_bandwidth),
        "vc_buf_size": str(args.vc_buf_size),
    }

    rows: list[dict[str, object]] = []
    experiments_done: list[dict[str, object]] = []
    state_lock = Lock()
    active_state = {"count": 0}
    stop_event = Event()
    started_at = time.time()
    total_experiments = len(experiments)

    monitor = Thread(
        target=monitor_progress,
        args=(
            run_dir,
            rows,
            experiments_done,
            state_lock,
            active_state,
            total_experiments,
            started_at,
            args.heartbeat_secs,
            args.status_history_secs,
            stop_event,
        ),
        daemon=True,
    )
    monitor.start()

    try:
        with ThreadPoolExecutor(max_workers=args.workers) as pool:
            futures = {}
            for exp in experiments:
                exp_bw_override = dict(bandwidth_override)
                if exp.structure == "B100_Core_Rotate":
                    exp_bw_override["xbar_xbar_bandwidth"] = str(args.rotate_xbar_xbar_bandwidth)
                with state_lock:
                    active_state["count"] += 1
                futures[pool.submit(run_experiment, exp, run_dir, args, exp_bw_override)] = exp

            for future in as_completed(futures):
                exp = futures[future]
                exp_rows, exp_status = future.result()
                with state_lock:
                    rows.extend(exp_rows)
                    experiments_done.append(exp_status)
                    active_state["count"] -= 1
                    write_summary(run_dir, rows)
                    write_experiment_status(run_dir, experiments_done)
                print(
                    f"[{exp_status['status'].upper()}] "
                    f"{exp.structure} / {exp.scenario} / {exp.routing} "
                    f"completed ({exp_status['rows']} sweep rows)"
                )
    finally:
        with state_lock:
            write_summary(run_dir, rows)
            write_experiment_status(run_dir, experiments_done)
            write_heartbeat(run_dir, rows, experiments_done, total_experiments, 0, started_at)
            append_status_history(run_dir, rows, experiments_done, total_experiments, 0, started_at)
        stop_event.set()
        monitor.join(timeout=2.0)

    print(
        f"Done. Experiments={len(experiments)} "
        f"CompletedExperiments={len(experiments_done)} "
        f"CompletedRows={len([r for r in rows if r.get('injection_rate', '') not in ('', None)])}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
