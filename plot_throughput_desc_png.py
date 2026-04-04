import argparse
import csv
from collections import defaultdict
from pathlib import Path

import matplotlib.pyplot as plt


SCENARIO_ORDER = ["GPU-HBM", "Remote", "All"]
SCENARIO_TITLE = {
    "GPU-HBM": "G2HAll",
    "Remote": "RemoteG2HAll",
    "All": "NodeAll",
}
STRUCTURE_ORDER = ["B100_Global", "B100_Core_Rotate", "Rubin_Ultra"]
STRUCTURE_TITLE = {
    "B100_Global": "B200",
    "B100_Core_Rotate": "B200 rotate",
    "Rubin_Ultra": "Rubin Ultra",
}
ROUTING_ORDER = [
    "baseline",
    "fixed_min",
    "min_adaptive",
    "min_oblivious",
    "near_min_random_1",
    "near_min_random_2",
]
ROUTING_LABEL = {
    "baseline": "Baseline",
    "fixed_min": "FixedMin",
    "min_adaptive": "MinAdaptive",
    "min_oblivious": "MinOblivious",
    "near_min_random_1": "NearMinRnd k=1",
    "near_min_random_2": "NearMinRnd k=2",
}
ROUTING_COLOR = {
    "baseline": "#1f77b4",
    "fixed_min": "#2ca02c",
    "min_adaptive": "#ff7f0e",
    "min_oblivious": "#d62728",
    "near_min_random_1": "#9467bd",
    "near_min_random_2": "#8c564b",
}
ROUTING_MARKER = {
    "baseline": "o",
    "fixed_min": "D",
    "min_adaptive": "^",
    "min_oblivious": "s",
    "near_min_random_1": "P",
    "near_min_random_2": "X",
}
METRIC_INFO = {
    "accepted_rate": {
        "title": "Throughput vs Injection Rate",
        "ylabel": "Accepted Rate",
        "suffix": "throughput",
    },
    "latency": {
        "title": "Latency vs Injection Rate",
        "ylabel": "Average Packet Latency (cycles)",
        "suffix": "latency",
    },
}


def load_rows(csv_path: Path):
    rows = []
    with csv_path.open(newline="", encoding="utf-8") as f:
        reader = csv.DictReader(f)
        for row in reader:
            if row.get("status") != "ok":
                continue
            row["injection_rate"] = float(row["injection_rate"])
            row["accepted_rate"] = float(row["accepted_rate"])
            row["latency"] = float(row["latency"])
            rows.append(row)
    return rows


def plot_structure(rows, structure: str, metric: str, out_path: Path):
    filtered = [r for r in rows if r["structure"] == structure]
    if metric == "latency":
        filtered = [
            r
            for r in filtered
            if r.get("latency_status", "valid") == "valid"
            and r.get("note", "") != "unstable"
        ]
    if not filtered:
        return False

    grouped = defaultdict(list)
    for row in filtered:
        grouped[(row["scenario"], row["routing"])].append(row)

    fig, axes = plt.subplots(
        nrows=3,
        ncols=1,
        figsize=(11.5, 14.5),
        sharex=True,
        facecolor="white",
    )

    for ax, scenario in zip(axes, SCENARIO_ORDER):
        for routing in ROUTING_ORDER:
            series = grouped.get((scenario, routing), [])
            if not series:
                continue
            series = sorted(series, key=lambda r: r["injection_rate"])
            xs = [r["injection_rate"] for r in series]
            ys = [r[metric] for r in series]
            ax.plot(
                xs,
                ys,
                label=ROUTING_LABEL.get(routing, routing),
                color=ROUTING_COLOR.get(routing, "#333333"),
                marker=ROUTING_MARKER.get(routing, "o"),
                linewidth=2.4,
                markersize=6.2,
            )

        ax.set_title(SCENARIO_TITLE.get(scenario, scenario), fontsize=18, pad=10)
        ax.set_ylabel(METRIC_INFO[metric]["ylabel"], fontsize=15)
        ax.tick_params(axis="both", labelsize=12)
        ax.grid(True, color="#d9d9d9", linewidth=0.8, alpha=0.8)
        ax.set_facecolor("white")
        ax.set_xlim(0.0, 1.0)

    axes[-1].set_xlabel("Injection Rate", fontsize=16)
    axes[-1].set_xticks([i / 10 for i in range(0, 11)])

    handles, labels = axes[0].get_legend_handles_labels()
    fig.suptitle(
        f"{STRUCTURE_TITLE.get(structure, structure)} {METRIC_INFO[metric]['title']}",
        fontsize=21,
        y=0.99,
    )
    fig.legend(
        handles,
        labels,
        loc="upper center",
        bbox_to_anchor=(0.5, 0.958),
        ncol=3,
        fontsize=13,
        frameon=False,
        columnspacing=1.5,
        handletextpad=0.6,
    )
    fig.tight_layout(rect=[0.05, 0.05, 0.98, 0.91])
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_path, dpi=220, bbox_inches="tight", pad_inches=0.08, facecolor="white")
    plt.close(fig)
    return True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--summary-csv", required=True)
    parser.add_argument("--out-dir", required=True)
    args = parser.parse_args()

    rows = load_rows(Path(args.summary_csv))
    out_dir = Path(args.out_dir)

    for structure in STRUCTURE_ORDER:
        for metric, info in METRIC_INFO.items():
            plot_structure(
                rows,
                structure,
                metric,
                out_dir / f"{structure}__{info['suffix']}_stacked_partial.png",
            )


if __name__ == "__main__":
    main()
