#!/usr/bin/env python3
"""
plot_synth.py - comparative plots from results/synth_results/csv/*.csv
Output: results/synth_results/plots/*.png

  01_strategy_area_fmax.png    area vs reg-to-reg Fmax (ss + tt) per strategy, Pareto front
  02_strategy_area_cells.png   area / cells / buffers per strategy
  03_cell_mix.png              area by cell category per strategy
  04_corner_fmax.png           Fmax at all 16 corners for the chosen netlists
  05_corner_heatmap.png        Fmax heatmap: strategy x corner
  06_corner_hold.png           worst hold slack per corner (pre-CTS)
  07_corner_power.png          power per corner (internal / switching / leakage)
  08_voltage_temp.png          Fmax vs supply voltage, per process/temperature
  09_clock_sweep.png           target clock vs area and achieved Fmax
  10_drv_violations.png        max slew / fanout / cap violations per strategy
"""
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import pandas as pd  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent.parent / "results" / "synth_results"
CSV, PLOTS = ROOT / "csv", ROOT / "plots"
PLOTS.mkdir(parents=True, exist_ok=True)

plt.rcParams.update({"figure.dpi": 130, "axes.grid": True, "grid.alpha": 0.3,
                     "axes.spines.top": False, "axes.spines.right": False, "font.size": 9})
PROC_COLOR = {"ss": "#c0392b", "tt": "#2471a3", "ff": "#229954"}

runs = pd.read_csv(CSV / "synth_runs.csv")
mix = pd.read_csv(CSV / "cell_mix.csv")
sta = pd.read_csv(CSV / "sta_corners.csv")

at20 = runs[runs.target_period_ns == 20].copy()
order = ["AREA 0", "AREA 1", "AREA 2", "AREA 3", "DELAY 0", "DELAY 1", "DELAY 2", "DELAY 3", "DELAY 4"]
at20["o"] = at20.strategy.map(order.index)
at20 = at20.sort_values("o")
s20 = sta[sta.target_period_ns == 20]


def fmax(run, corner):
    r = s20[(s20.run == run) & (s20.corner == corner)]
    return float(r.fmax_r2r_MHz.iloc[0]) if len(r) else float("nan")


at20["fmax_ss"] = [fmax(r, "ss_100C_1v60") for r in at20.run]
at20["fmax_tt"] = [fmax(r, "tt_025C_1v80") for r in at20.run]

# chosen netlists for the corner plots: default, smallest, fastest at ss
best_area = at20.loc[at20.area_um2.idxmin(), "run"]
best_speed = at20.loc[at20.fmax_ss.idxmax(), "run"]
best_tt = at20.loc[at20.fmax_tt.idxmax(), "run"]
chosen = list(dict.fromkeys(["syn_area_0_20ns", best_area, best_speed, best_tt]))
label = {r: at20.set_index("run").strategy[r] for r in at20.run}

# ---- 01 area vs Fmax -------------------------------------------------------
fig, ax = plt.subplots(figsize=(7, 4.6))
for col, corner, mk in (("fmax_ss", "ss 100°C 1.60 V (worst)", "o"), ("fmax_tt", "tt 25°C 1.80 V", "s")):
    ax.scatter(at20[col], at20.area_um2 / 1e3, marker=mk, s=45, label=corner,
               color=PROC_COLOR["ss" if "ss" in col else "tt"])
    for _, r in at20.iterrows():
        ax.annotate(r.strategy, (r[col], r.area_um2 / 1e3), fontsize=7,
                    xytext=(4, 3), textcoords="offset points")
p = at20.sort_values("fmax_ss", ascending=False)
front, best = [], float("inf")
for _, r in p.iterrows():
    if r.area_um2 < best:
        front.append(r)
        best = r.area_um2
if front:
    f = pd.DataFrame(front).sort_values("fmax_ss")
    ax.plot(f.fmax_ss, f.area_um2 / 1e3, "--", color=PROC_COLOR["ss"], alpha=0.5, label="Pareto front (ss)")
ax.set_xlabel("reg-to-reg Fmax, pre-layout (MHz)")
ax.set_ylabel("cell area (×1000 µm²)")
ax.set_title("ringsec80_top, sky130_fd_sc_hd: synthesis strategy trade-off (20 ns target)")
ax.legend(fontsize=8)
fig.tight_layout()
fig.savefig(PLOTS / "01_strategy_area_fmax.png")
plt.close(fig)

# ---- 02 area / cells / buffers per strategy --------------------------------
fig, axs = plt.subplots(1, 3, figsize=(11, 3.6))
for ax, col, title, scale in ((axs[0], "area_um2", "cell area (×1000 µm²)", 1e3),
                              (axs[1], "cells", "standard cells", 1),
                              (axs[2], "buffers", "buffers inserted by ABC", 1)):
    b = ax.bar(at20.strategy, at20[col] / scale,
               color=["#5d6d7e" if s.startswith("AREA") else "#d68910" for s in at20.strategy])
    ax.bar_label(b, fmt="%.1f" if scale > 1 else "%d", fontsize=7)
    ax.set_title(title)
    ax.tick_params(axis="x", rotation=60)
    lo = (at20[col] / scale).min()
    ax.set_ylim(lo * 0.9 if col != "buffers" else 0, None)
fig.suptitle("Synthesis strategies at 20 ns (grey = AREA, orange = DELAY)")
fig.tight_layout()
fig.savefig(PLOTS / "02_strategy_area_cells.png")
plt.close(fig)

# ---- 03 cell mix -------------------------------------------------------------
m = mix[mix.run.isin(at20.run)].pivot_table(index="run", columns="category", values="area_um2", fill_value=0)
m = m.loc[at20.run]
m.index = [label[r] for r in m.index]
cats = m.sum().sort_values(ascending=False).index
fig, ax = plt.subplots(figsize=(8, 4.2))
bottom = None
cmap = plt.get_cmap("tab10")
for i, c in enumerate(cats):
    ax.bar(m.index, m[c] / 1e3, bottom=bottom, label=c, color=cmap(i))
    bottom = m[c] / 1e3 if bottom is None else bottom + m[c] / 1e3
ax.set_ylabel("area (×1000 µm²)")
ax.set_title("Where the area goes: cell categories per strategy")
ax.tick_params(axis="x", rotation=45)
ax.legend(fontsize=7, ncol=2, loc="lower right")
fig.tight_layout()
fig.savefig(PLOTS / "03_cell_mix.png")
plt.close(fig)

# ---- 04 Fmax at all corners ---------------------------------------------------
corner_order = (s20[s20.run == chosen[0]].sort_values("fmax_r2r_MHz").corner.tolist())
fig, ax = plt.subplots(figsize=(10, 4.3))
w = 0.8 / len(chosen)
for i, r in enumerate(chosen):
    d = s20[s20.run == r].set_index("corner").loc[corner_order]
    x = [j + (i - (len(chosen) - 1) / 2) * w for j in range(len(d))]
    ax.bar(x, d.fmax_r2r_MHz, width=w, label=label[r])
ax.set_xticks(range(len(corner_order)))
ax.set_xticklabels(corner_order, rotation=60, ha="right", fontsize=7)
for t, c in zip(ax.get_xticklabels(), corner_order):
    t.set_color(PROC_COLOR[c[:2]])
ax.axhline(50, color="k", lw=0.8, ls=":")
ax.text(0, 52, "50 MHz target (20 ns)", fontsize=7)
ax.set_ylabel("reg-to-reg Fmax, pre-layout (MHz)")
ax.set_title("Fmax at all 16 sky130_fd_sc_hd corners (red = ss, blue = tt, green = ff)")
ax.legend(fontsize=8)
fig.tight_layout()
fig.savefig(PLOTS / "04_corner_fmax.png")
plt.close(fig)

# ---- 05 heatmap -------------------------------------------------------------
h = s20.pivot_table(index="strategy", columns="corner", values="fmax_r2r_MHz")
h = h.loc[[s for s in order if s in h.index], corner_order]
fig, ax = plt.subplots(figsize=(11, 4))
im = ax.imshow(h.values, aspect="auto", cmap="viridis")
ax.set_xticks(range(len(h.columns)))
ax.set_xticklabels(h.columns, rotation=60, ha="right", fontsize=7)
ax.set_yticks(range(len(h.index)))
ax.set_yticklabels(h.index)
for i in range(h.shape[0]):
    for j in range(h.shape[1]):
        v = h.values[i, j]
        ax.text(j, i, f"{v:.0f}", ha="center", va="center", fontsize=6,
                color="white" if v < h.values.mean() else "black")
fig.colorbar(im, ax=ax, label="Fmax (MHz)")
ax.set_title("Reg-to-reg Fmax (MHz), strategy × corner, pre-layout")
fig.tight_layout()
fig.savefig(PLOTS / "05_corner_heatmap.png")
plt.close(fig)

# ---- 06 hold -------------------------------------------------------------------
fig, ax = plt.subplots(figsize=(10, 4))
for i, r in enumerate(chosen):
    d = s20[s20.run == r].set_index("corner").loc[corner_order]
    x = [j + (i - (len(chosen) - 1) / 2) * w for j in range(len(d))]
    ax.bar(x, d.hold_ws_ns * 1e3, width=w, label=label[r])
ax.axhline(0, color="k", lw=0.8)
ax.set_xticks(range(len(corner_order)))
ax.set_xticklabels(corner_order, rotation=60, ha="right", fontsize=7)
ax.set_ylabel("worst hold slack (ps)")
ax.set_title("Hold slack per corner, before clock tree (negative = PnR must add hold buffers)")
ax.legend(fontsize=8)
fig.tight_layout()
fig.savefig(PLOTS / "06_corner_hold.png")
plt.close(fig)

# ---- 07 power ------------------------------------------------------------------
d = s20[s20.run == chosen[0]].set_index("corner").loc[corner_order]
fig, ax = plt.subplots(figsize=(10, 4))
ax.bar(d.index, d.power_internal_mW, label="internal")
ax.bar(d.index, d.power_switching_mW, bottom=d.power_internal_mW, label="switching")
ax.bar(d.index, d.power_leakage_uW / 1e3, bottom=d.power_internal_mW + d.power_switching_mW, label="leakage")
ax.set_ylabel("power at 50 MHz (mW, vectorless)")
ax.set_title(f"Power per corner, {label[chosen[0]]} netlist (default activity, no wires)")
ax.tick_params(axis="x", rotation=60, labelsize=7)
ax.legend(fontsize=8)
fig.tight_layout()
fig.savefig(PLOTS / "07_corner_power.png")
plt.close(fig)

# ---- 08 voltage / temperature ---------------------------------------------------
d = s20[s20.run == chosen[0]]
fig, ax = plt.subplots(figsize=(7, 4.3))
for (proc, temp), g in d.groupby(["process", "temp_C"]):
    g = g.sort_values("voltage_V")
    ax.plot(g.voltage_V, g.fmax_r2r_MHz, marker="o", color=PROC_COLOR[proc],
            alpha=1.0 if temp < 50 else 0.55, ls="-" if temp < 50 else "--",
            label=f"{proc} {temp}°C")
ax.set_xlabel("supply voltage (V)")
ax.set_ylabel("reg-to-reg Fmax (MHz)")
ax.set_title(f"Fmax vs voltage and temperature ({label[chosen[0]]})")
ax.legend(fontsize=7)
fig.tight_layout()
fig.savefig(PLOTS / "08_voltage_temp.png")
plt.close(fig)

# ---- 09 clock sweep --------------------------------------------------------------
cs = runs[runs.strategy.isin(["AREA 0", "DELAY 0"])].copy()
cs["pwr_tt"] = [float(sta[(sta.run == r) & (sta.corner == "tt_025C_1v80")].power_total_mW.iloc[0]) for r in cs.run]
cs["f_MHz"] = 1000.0 / cs.target_period_ns
fig, axs = plt.subplots(1, 2, figsize=(10, 3.8))
for st, g in cs.groupby("strategy"):
    g = g.sort_values("target_period_ns")
    axs[0].plot(g.target_period_ns, g.area_um2 / 1e3, "o-", label=st)
    axs[1].plot(g.f_MHz, g.pwr_tt, "o-", label=st)
axs[0].set_xlabel("synthesis clock target (ns)")
axs[0].set_ylabel("cell area (×1000 µm²)")
axs[0].set_title("Area vs clock target: identical netlists")
axs[0].invert_xaxis()
axs[0].text(0.03, 0.5, "LibreLane passes -D to ABC, but these scripts use it\n"
            "only in 'retime' (no effect without SYNTH_ABC_DFF):\n"
            "the mapped netlist does not depend on the target.",
            transform=axs[0].transAxes, fontsize=7, va="center")
axs[1].set_xlabel("clock frequency (MHz)")
axs[1].set_ylabel("power at tt 25°C 1.80 V (mW)")
axs[1].set_title("Power scales linearly with clock (same netlist)")
for a in axs:
    a.legend(fontsize=8)
fig.tight_layout()
fig.savefig(PLOTS / "09_clock_sweep.png")
plt.close(fig)

# ---- 10 design-rule violations -------------------------------------------------
fig, ax = plt.subplots(figsize=(8, 3.8))
x = range(len(at20))
for i, (col, lab) in enumerate((("max_slew_violations", "max slew"),
                                ("max_fanout_violations", "max fanout"),
                                ("max_cap_violations", "max cap"))):
    ax.bar([j + (i - 1) * 0.27 for j in x], at20[col], width=0.27, label=lab)
ax.set_xticks(list(x))
ax.set_xticklabels(at20.strategy, rotation=45)
ax.set_yscale("log")
ax.set_ylabel("violations (log scale)")
ax.set_title("Design-rule violations before PnR (fixed later by OpenROAD repair_design)")
ax.legend(fontsize=8, loc="upper left", bbox_to_anchor=(1.0, 1.0))
fig.tight_layout()
fig.savefig(PLOTS / "10_drv_violations.png")
plt.close(fig)

print("chosen netlists:", chosen)
for p in sorted(PLOTS.glob("*.png")):
    print(p)
