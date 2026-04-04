# Latency Desc Scenarios Guide

This guide explains how to run the `3 structures / 6 routings / 3 scenarios`
latency-mode sweep with:

- `run_latency_desc_scenarios.py`

This runner reuses the same request-reply scenario definitions that were used
for the desc throughput workflow.

## 1. What This Runner Does

The runner launches latency-mode sweeps for:

- Structures
  - `B100_Global` (`B200`)
  - `B100_Core_Rotate` (`B200 rotate`)
  - `Rubin_Ultra`
- Routings
  - `baseline`
  - `min_oblivious`
  - `fixed_min`
  - `min_adaptive`
  - `near_min_random_1`
  - `near_min_random_2`
- Scenarios
  - `GPU-HBM`
  - `Remote`
  - `All`

Sweep behavior:

- coarse step: `0.05`
- finest step: `0.001`
- latency threshold: `30000`
- adaptive refinement engine: `utils/sweep.sh`

## 2. Scenario Semantics

The scenario definitions are the same as the desc throughput workflow.

- `GPU-HBM`
  - `traffic = gpu`
  - `injection_process = gpu_bernoulli`
  - `remote_only = 0`
  - `use_read_write = 1`
- `Remote`
  - `traffic = gpu`
  - `injection_process = gpu_bernoulli`
  - `remote_only = 1`
  - `use_read_write = 1`
- `All`
  - `traffic = hbmnet_all`
  - `injection_process = bernoulli`
  - `use_read_write = 1`

`All` traffic rules:

- `SM -> all L2` is allowed
- `SM -> SM` is allowed only across different Xbars
- `L2 -> all SM` is allowed
- `L2 -> L2` is allowed only across different HBM stacks
- self traffic is excluded

## 3. Default Assumptions

The default bandwidth and VC settings match the current desc throughput study.

- `latency_thres = 30000`
- `initial_step = 0.05`
- `minimum_step = 0.001`
- `workers = min(10, cpu_count)`

Bandwidth and VC defaults:

- `B100_Global`, `Rubin_Ultra`
  - `xbar_xbar = 32`
- `B100_Core_Rotate`
  - `xbar_xbar = 28`
- shared settings
  - `xbar_hbm = 10`
  - `xbar_mc = 18`
  - `mc_hbm = 24`
  - `mc_mc = 12`
  - `num_vcs = 4` from the base config
  - `vc_buf_size = 384`

## 4. Required Tools

Required:

- `python3`
- `sh`
- `make`
- `g++` or an equivalent C++ toolchain

Required repository files:

- `src/booksim`
- `utils/sweep.sh`
- `experiments.csv`
- `experiments_loader.py`
- `src/examples/hbmnet_accelsim_config`

Optional for plotting:

- `numpy`
- `matplotlib`

## 5. Build

Build the BookSim binary first.

Linux or WSL:

```bash
cd /path/to/MICRO_2026_Booksim/src
make
```

The runner expects:

- `src/booksim`

## 6. Basic Run

Run the full latency desc-scenario sweep:

```bash
cd /path/to/MICRO_2026_Booksim
python3 run_latency_desc_scenarios.py
```

## 7. Useful Options

Examples:

```bash
python3 run_latency_desc_scenarios.py --workers 10
python3 run_latency_desc_scenarios.py --structures B100_Global
python3 run_latency_desc_scenarios.py --scenarios GPU-HBM Remote
python3 run_latency_desc_scenarios.py --routings baseline min_oblivious fixed_min
python3 run_latency_desc_scenarios.py --results-tag my_test
```

To dry-run experiment enumeration only:

```bash
python3 run_latency_desc_scenarios.py --dry-run
```

## 8. Background Run

Linux or WSL example:

```bash
nohup python3 run_latency_desc_scenarios.py \
  --workers 10 \
  --results-tag latency_desc_bg \
  > latency_desc_bg.log 2>&1 &
```

The runner writes:

- `progress_heartbeat.txt`
- `status_history.csv`
- `summary_all.csv`
- `experiment_status.csv`

inside the run directory under `results/`.

## 9. Resume

To continue a partially finished run:

```bash
python3 run_latency_desc_scenarios.py \
  --resume-dir /path/to/existing/results/latency_desc_scenarios_... \
  --skip-existing
```

## 10. Output Layout

Each run directory contains:

- `manifest.csv`
- `summary_all.csv`
- `experiment_status.csv`
- `progress_heartbeat.txt`
- `status_history.csv`

Each experiment subdirectory contains:

- `latency_sweep.csv`
- `sweep.txt`
- `configs/sweep_base.cfg`

## 11. Notes

- Adaptive coarse-to-fine behavior comes from `utils/sweep.sh`.
- The runner keeps the same scenario semantics as the desc throughput flow.
- This is the recommended path if you want clean `Injection rate vs. Latency`
  data instead of using latency values collected incidentally during
  throughput-mode sweeps.
