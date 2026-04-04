BookSim Interconnection Network Simulator
=========================================

BookSim is a cycle-accurate interconnection network simulator.
Originally developed for and introduced with the [Principles and Practices of Interconnection Networks](http://cva.stanford.edu/books/ppin/) book, its functionality has since been continuously extended.
The current major release, BookSim 2.0, supports a wide range of topologies such as mesh, torus and flattened butterfly networks, provides diverse routing algorithms and includes numerous options for customizing the network's router microarchitecture.

---

## Branch Guide For This Repo

This repository does not currently use a `main` branch. The default branch is:

- `codex/analysis-handoff-20260401`

For the latency desc-scenario workflow added by Codex, use this branch:

- `codex/latency-desc-scenarios-20260404`

That branch contains:

- `run_latency_desc_scenarios.py`
- `LATENCY_DESC_SCENARIOS_GUIDE.md`
- the `hbmnet_all` traffic support used by the `All` scenario
- the `write_reply_end_vc` config fix in `src/examples/hbmnet_accelsim_config`

## Quick Start

```bash
git clone https://github.com/SysArch-HyowonAn/MICRO_2026_Booksim.git
cd MICRO_2026_Booksim
git checkout codex/latency-desc-scenarios-20260404
cd src
make
cd ..
python3 run_latency_desc_scenarios.py --dry-run
```

For the full run instructions, background execution, resume, heartbeat files,
and output layout, see:

- `LATENCY_DESC_SCENARIOS_GUIDE.md`

---

If you use BookSim in your research, we would appreciate the following citation in any publications to which it has contributed:

Nan Jiang, Daniel U. Becker, George Michelogiannakis, James Balfour, Brian Towles, John Kim and William J. Dally. A Detailed and Flexible Cycle-Accurate Network-on-Chip Simulator. In *Proceedings of the 2013 IEEE International Symposium on Performance Analysis of Systems and Software*, 2013.
