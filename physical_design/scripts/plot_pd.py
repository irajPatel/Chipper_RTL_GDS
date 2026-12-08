#!/usr/bin/env python3
"""
plot_pd.py - comparative plots of the physical-design stages, from physical_design/csv/*.csv
(+ the DEFs for the placement maps).

  python3 scripts/plot_pd.py [run_tag]

Writes PNGs to <stage folder>/plots/ and physical_design/plots/ (overview).
"""
import csv
import re
import sys
from collections import defaultdict
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402

PD = Path(__file__).resolve().parent.parent
TAG = sys.argv[1] if len(sys.argv) > 1 else "pnr"
RUN = PD / "runs" / TAG
CSV = PD / "csv"
PERIOD = 20.0
STAGES = [("pre", "pre-placement\n(synth netlist)"), ("place", "post-placement"),
          ("cts", "post-CTS"), ("route", "post-route\n(SPEF)")]
COL = {"pre": "#9e9e9e", "place": "#1f77b4", "cts": "#ff7f0e", "route": "#2ca02c"}
plt.rcParams.update({"figure.dpi": 110, "axes.grid": True, "grid.alpha": 0.3, "font.size": 9})


def read(name):
    p = CSV / name
    if not p.exists():
        return []
    rows = list(csv.DictReader(open(p)))
    for r in rows:
        for k, v in r.items():
            try:
                r[k] = float(v)
            except (TypeError, ValueError):
                pass
    return rows


def save(fig, rel):
    out = PD / rel
    out.parent.mkdir(parents=True, exist_ok=True)
    fig.tight_layout()
    fig.savefig(out)
    plt.close(fig)
    print("  wrote", rel)


def corner_order(rows):
    cs = sorted({r["corner"] for r in rows},
                key=lambda c: ({"ss": 0, "tt": 1, "ff": 2}[c[:2]], float(re.search(r"(\d)v(\d+)", c).group(1)
                               + "." + re.search(r"(\d)v(\d+)", c).group(2)), c))
    return cs


def sel(rows, stage, rc=None):
    out = {}
    for r in rows:
        if r["stage"] != stage:
            continue
        if stage == "route" and r["rc"] != (rc or "nom"):
            continue
        out[r["corner"]] = r
    return out


# ---------------------------------------------------------------------------
def plot_stage_metric(rows, key, ylabel, title, rel, target=None, ylim=None):
    cs = corner_order(rows)
    x = np.arange(len(cs))
    fig, ax = plt.subplots(figsize=(12, 4.8))
    w = 0.2
    for i, (st, lab) in enumerate(STAGES):
        d = sel(rows, st)
        if not d:
            continue
        y = [d[c][key] if c in d else np.nan for c in cs]
        ax.bar(x + (i - 1.5) * w, y, w, label=lab.replace("\n", " "), color=COL[st])
    if target is not None:
        ax.axhline(target, color="red", ls="--", lw=1)
    ax.set_xticks(x, cs, rotation=45, ha="right")
    ax.set_ylabel(ylabel)
    ax.set_title(title)
    if ylim:
        ax.set_ylim(*ylim)
    ax.legend(ncol=4, fontsize=8)
    save(fig, rel)


def plot_route_heatmap(rows, key, title, rel, fmt="{:.2f}", cmap="RdYlGn"):
    cs = corner_order([r for r in rows if r["stage"] == "route"])
    rcs = ["min", "nom", "max"]
    data = np.array([[sel(rows, "route", rc).get(c, {}).get(key, np.nan) for c in cs] for rc in rcs], float)
    fig, ax = plt.subplots(figsize=(13, 3.2))
    lim = np.nanmax(np.abs(data))
    im = ax.imshow(data, cmap=cmap, aspect="auto", vmin=-lim if cmap == "RdYlGn" else None,
                   vmax=lim if cmap == "RdYlGn" else None)
    for i in range(len(rcs)):
        for j in range(len(cs)):
            if not np.isnan(data[i, j]):
                ax.text(j, i, fmt.format(data[i, j]), ha="center", va="center", fontsize=7)
    ax.set_xticks(range(len(cs)), cs, rotation=45, ha="right")
    ax.set_yticks(range(3), [f"RC {r}" for r in rcs])
    ax.set_title(title)
    ax.grid(False)
    fig.colorbar(im, ax=ax, fraction=0.02)
    save(fig, rel)


def plot_lineage(rows, rel):
    """Fmax and hold at the 3 sign-off corners through the stages (incl. LibreLane's own STA steps)."""
    corners = ["ss_100C_1v60", "tt_025C_1v80", "ff_n40C_1v95"]
    fig, axs = plt.subplots(1, 2, figsize=(12, 4.2))
    for c, mk in zip(corners, "os^"):
        f, h = [], []
        for st, _ in STAGES:
            r = sel(rows, st).get(c)
            f.append(r["fmax_r2r_MHz"] if r else np.nan)
            h.append(r["hold_ws"] * 1000 if r else np.nan)
        axs[0].plot(range(4), f, marker=mk, label=c)
        axs[1].plot(range(4), h, marker=mk, label=c)
    for ax in axs:
        ax.set_xticks(range(4), [s[1] for s in STAGES], fontsize=8)
        ax.legend(fontsize=8)
    axs[0].axhline(1000 / PERIOD, color="red", ls="--", lw=1)
    axs[0].set_ylabel("reg-to-reg Fmax (MHz)")
    axs[0].set_title("Fmax through the flow (red = 50 MHz target)")
    axs[1].axhline(0, color="red", ls="--", lw=1)
    axs[1].set_ylabel("worst hold slack (ps)")
    axs[1].set_title("Hold slack through the flow")
    save(fig, rel)


def plot_librelane_sta(rows, rel):
    """LibreLane's own STA steps (nominal RC): setup / hold WS per step at tt/ss/ff."""
    if not rows:
        return
    steps = sorted({(int(r["step"]), r["name"]) for r in rows})
    labels = [f"{n}\n{name.replace('openroad-', '')}" for n, name in steps]
    fig, axs = plt.subplots(1, 3, figsize=(15, 4.2))
    for corner, mk in (("nom_ss_100C_1v60", "o"), ("nom_tt_025C_1v80", "s"), ("nom_ff_n40C_1v95", "^")):
        for ax, key, sc in ((axs[0], "setup_ws", 1), (axs[1], "hold_ws", 1000), (axs[2], "slew_vio", 1)):
            y = []
            for n, name in steps:
                v = [r[key] for r in rows if int(r["step"]) == n and r["corner"] == corner]
                y.append(v[0] * sc if v and v[0] != "" else np.nan)
            ax.plot(range(len(steps)), y, marker=mk, label=corner)
    for ax, t in zip(axs, ("setup worst slack (ns)", "hold worst slack (ps)", "max-slew violations")):
        ax.set_xticks(range(len(steps)), labels, rotation=45, ha="right", fontsize=7)
        ax.set_title(t)
        ax.legend(fontsize=7)
    axs[1].axhline(0, color="red", ls="--", lw=1)
    axs[2].set_yscale("symlog")
    save(fig, rel)


def plot_cells(rows, rel):
    if not rows:
        return
    # fill cells (added at the very end to fill the empty sites) would dwarf everything else
    classes = sorted({k.split(":", 1)[1] for r in rows for k in r if k.startswith("count:")} - {"fill_cell"})
    labels = [f"{int(r['step'])} {r['name'].replace('openroad-', '').replace('odb-', '')}" for r in rows]
    fig, axs = plt.subplots(1, 2, figsize=(14, 4.8))
    bottom_c = np.zeros(len(rows))
    bottom_a = np.zeros(len(rows))
    cmap = plt.get_cmap("tab20")
    for i, c in enumerate(classes):
        yc = np.array([r.get(f"count:{c}", 0) or 0 for r in rows], float)
        ya = np.array([r.get(f"area:{c}", 0) or 0 for r in rows], float) / 1000
        axs[0].bar(range(len(rows)), yc, bottom=bottom_c, label=c, color=cmap(i))
        axs[1].bar(range(len(rows)), ya, bottom=bottom_a, label=c, color=cmap(i))
        bottom_c += yc
        bottom_a += ya
    for ax, t in zip(axs, ("instances by class (without filler)", "cell area by class, k µm² (without filler)")):
        ax.set_xticks(range(len(rows)), labels, rotation=50, ha="right", fontsize=7)
        ax.set_title(t)
    axs[1].legend(fontsize=7, loc="upper left", bbox_to_anchor=(1, 1))
    save(fig, rel)


def plot_runtime(rows, rel):
    rows = [r for r in rows if isinstance(r["runtime_s"], float)]
    agg = defaultdict(float)
    for r in rows:
        agg[r["stage"]] += r["runtime_s"]
    top = sorted(rows, key=lambda r: -r["runtime_s"])[:12]
    fig, axs = plt.subplots(1, 2, figsize=(13, 4.2))
    axs[0].bar(list(agg), [v / 60 for v in agg.values()], color="#4c72b0")
    axs[0].set_ylabel("minutes")
    axs[0].set_title("runtime per stage folder")
    axs[1].barh([f"{int(r['step'])}-{r['name']}" for r in top][::-1], [r["runtime_s"] / 60 for r in top][::-1],
                color="#dd8452")
    axs[1].set_xlabel("minutes")
    axs[1].set_title("12 slowest steps")
    save(fig, rel)


CAT_COLORS = [  # (label, test on (instance name, master), colour)
    ("flip-flops", lambda i, m: re.search(r"__(df|edf|sdf)", m), "#1f77b4"),
    ("clock tree buffers", lambda i, m: i.startswith(("clkbuf_", "clkload", "delaybuf")) or "clkbuf_" in i, "#d62728"),
    ("hold-fix delay cells", lambda i, m: i.startswith("hold") or "__dlygate" in m, "#9467bd"),
    ("repair buffers", lambda i, m: i.startswith(("rebuffer", "split", "max_length", "wire", "fanout", "input", "output", "load_slew")), "#ff7f0e"),
    ("tap / endcap / fill / decap", lambda i, m: re.search(r"__(tap|fill|decap)", m) or i.startswith(("TAP_", "PHY_", "FILLER")), "#e0e0e0"),
    ("logic", lambda i, m: True, "#2ca02c"),
]


def placement_map(def_path, rel, title):
    if not def_path.exists():
        print("  skip", rel, "(no DEF)")
        return
    text = def_path.read_text(errors="replace")
    dbu = int(re.search(r"UNITS DISTANCE MICRONS (\d+)", text).group(1))
    die = [int(v) / dbu for v in re.search(r"DIEAREA \( (\d+) (\d+) \) \( (\d+) (\d+) \)", text).groups()]
    comp = text[text.index("COMPONENTS"):text.index("END COMPONENTS")]
    pts = defaultdict(list)
    for m in re.finditer(r"^\s*-\s+(\S+)\s+(\S+).*?\+\s+(?:PLACED|FIXED)\s+\(\s*(-?\d+)\s+(-?\d+)\s*\)", comp, re.M):
        inst, master, x, y = m.group(1), m.group(2), int(m.group(3)) / dbu, int(m.group(4)) / dbu
        for lab, test, _ in CAT_COLORS:
            if test(inst, master):
                pts[lab].append((x, y))
                break
    fig, ax = plt.subplots(figsize=(8, 8))
    for lab, _, col in CAT_COLORS[::-1]:
        if pts[lab]:
            a = np.array(pts[lab])
            ax.scatter(a[:, 0], a[:, 1], s=0.6 if "tap" in lab else 1.2, c=col, label=f"{lab} ({len(a)})",
                       linewidths=0)
    ax.set_xlim(die[0], die[2])
    ax.set_ylim(die[1], die[3])
    ax.set_aspect("equal")
    ax.set_xlabel("x (µm)")
    ax.set_ylabel("y (µm)")
    ax.set_title(title)
    ax.legend(markerscale=8, fontsize=8, loc="upper right")
    save(fig, rel)


def step_def(name):
    ds = sorted(d for d in RUN.iterdir() if re.match(rf"^\d+-{name}$", d.name))
    return (ds[-1] / "ringsec80_top.def") if ds else Path("/nonexistent")


def plot_iterations(rows, rel):
    if len(rows) < 2:
        return
    items = [("antenna__violating__nets", "antenna-violating nets"),
             ("design__max_slew_violation__count", "max-slew violations (worst corner)"),
             ("design__max_cap_violation__count", "max-cap violations"),
             ("timing__setup__ws", "setup WS, worst corner (ns)"),
             ("timing__hold__ws", "hold WS, worst corner (ns)"),
             ("design__instance__count", "instances (incl. fill)")]
    fig, axs = plt.subplots(1, len(items), figsize=(17, 3.6))
    names = [r["run"] for r in rows]
    for ax, (k, t) in zip(axs, items):
        y = [r.get(k, np.nan) if r.get(k, "") != "" else np.nan for r in rows]
        bars = ax.bar(names, y, color=["#d62728", "#2ca02c", "#1f77b4", "#ff7f0e"][:len(rows)])
        for b, v in zip(bars, y):
            ax.text(b.get_x() + b.get_width() / 2, b.get_height(), f"{v:.3g}", ha="center", va="bottom", fontsize=8)
        ax.set_title(t, fontsize=9)
    save(fig, rel)


def main():
    st = read("stage_sta.csv")
    ll = read("librelane_sta.csv")
    if st:
        pre = [r for r in st if r["stage"] == "pre"]
        if pre:
            plot_stage_metric(pre, "setup_ws", "worst setup slack (ns)", "Pre-placement STA: setup slack per corner",
                              "02_synthesis_sta/plots/01_pre_setup_slack.png", target=0)
            plot_stage_metric(pre, "fmax_r2r_MHz", "MHz", "Pre-placement reg-to-reg Fmax (red = 50 MHz)",
                              "02_synthesis_sta/plots/02_pre_fmax.png", target=50)
        plot_stage_metric(st, "setup_ws", "worst setup slack (ns)",
                          "Setup slack per corner: pre-placement -> placement -> CTS -> routed (RC nom)",
                          "plots/01_setup_slack_by_stage.png", target=0)
        plot_stage_metric(st, "hold_ws", "worst hold slack (ns)",
                          "Hold slack per corner by stage (red = 0)", "plots/02_hold_slack_by_stage.png", target=0)
        plot_stage_metric(st, "fmax_r2r_MHz", "MHz", "Reg-to-reg Fmax per corner by stage (red = 50 MHz target)",
                          "plots/03_fmax_by_stage.png", target=50)
        plot_stage_metric(st, "slew_vio", "violations", "Max-slew violations by stage (design-rule repair)",
                          "plots/04_slew_violations_by_stage.png")
        plot_lineage(st, "plots/05_fmax_hold_lineage.png")
        plot_stage_metric([r for r in st if r["stage"] in ("pre", "place", "cts")], "setup_ws",
                          "worst setup slack (ns)", "Post-placement / post-CTS vs pre-placement setup slack",
                          "04_placement/plots/01_setup_vs_pre.png", target=0)
        plot_stage_metric([r for r in st if r["stage"] in ("pre", "place", "cts")], "hold_ws",
                          "worst hold slack (ns)", "Post-placement / post-CTS vs pre-placement hold slack",
                          "04_placement/plots/02_hold_vs_pre.png", target=0)
        if any(r["stage"] == "route" for r in st):
            plot_route_heatmap(st, "setup_ws", "Sign-off setup worst slack (ns): 16 PVT corners x 3 RC extraction corners",
                               "05_routing/plots/01_signoff_setup_heatmap.png")
            plot_route_heatmap(st, "hold_ws", "Sign-off hold worst slack (ns)", "05_routing/plots/02_signoff_hold_heatmap.png",
                               fmt="{:.3f}")
            plot_route_heatmap(st, "fmax_r2r_MHz", "Sign-off reg-to-reg Fmax (MHz)",
                               "05_routing/plots/03_signoff_fmax_heatmap.png", fmt="{:.0f}", cmap="viridis")
            plot_stage_metric(st, "fmax_r2r_MHz", "MHz", "Fmax: all stages", "05_routing/plots/04_fmax_all_stages.png",
                              target=50)
    plot_librelane_sta(ll, "plots/06_librelane_sta_steps.png")
    plot_cells(read("cell_classes.csv"), "plots/07_cell_classes_by_step.png")
    plot_runtime(read("flow_steps.csv"), "plots/08_runtime.png")
    plot_iterations(read("iterations.csv"), "05_routing/plots/05_iterations.png")
    placement_map(step_def("openroad-globalplacement"), "04_placement/plots/03_map_global_placement.png",
                  "Global placement (before repair)")
    placement_map(step_def("openroad-detailedplacement"), "04_placement/plots/04_map_detailed_placement.png",
                  "Detailed placement (after design repair)")
    placement_map(step_def("openroad-resizertimingpostcts"), "04_placement/plots/05_map_post_cts.png",
                  "After CTS + timing repair: clock buffers and hold cells")


if __name__ == "__main__":
    main()
