#!/usr/bin/env python3
"""
collect_synth.py - turn the LibreLane synthesis runs and the 16-corner STA
reports into CSV files (results/synth_results/csv/):

  synth_runs.csv       one row per run: strategy, target clock, cells, area,
                       flip-flops, buffers, LibreLane nominal-corner metrics
  cell_mix.csv         per run: count + area by cell category
  sta_corners.csv      per run x corner: slack, reg-to-reg Fmax, hold, power
  critical_paths.csv   per run x corner: start/end of the reg-to-reg critical path

Run from Chipper_RTL_GDS/synth:  python3 scripts/collect_synth.py
"""
import csv
import json
import re
from pathlib import Path

SYN = Path(__file__).resolve().parent.parent
RUNS = SYN / "runs"
OUT = SYN.parent / "results" / "synth_results"
CSV = OUT / "csv"
LIB = Path.home() / ".ciel/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__tt_025C_1v80.lib"


def cell_areas():
    areas, cur = {}, None
    for line in LIB.read_text(errors="replace").splitlines():
        m = re.match(r'\s*cell\s*\(\s*"?([\w]+)"?\s*\)', line)
        if m:
            cur = m.group(1)
        m = re.match(r"\s*area\s*:\s*([\d.]+)", line)
        if m and cur and cur not in areas:
            areas[cur] = float(m.group(1))
    return areas


def category(cell):
    c = cell.replace("sky130_fd_sc_hd__", "")
    base = c.rsplit("_", 1)[0]
    if base.startswith(("df", "sdf", "edf", "dl")):
        return "flip-flops"
    if base.startswith(("xor", "xnor")):
        return "xor/xnor"
    if base.startswith("mux"):
        return "mux"
    if base.startswith(("buf", "clkbuf", "dlygate", "dlymetal")):
        return "buffers"
    if base.startswith(("inv", "clkinv")):
        return "inverters"
    if re.match(r"^(a|o)\d", base):
        return "AOI/OAI complex"
    if base.startswith(("and", "nand", "or", "nor")):
        return "and/or/nand/nor"
    return "other"


def corner_info(c):
    m = re.match(r"(tt|ss|ff)_(n?\d+)C_(\d)v(\d+)", c)
    proc, t, v1, v2 = m.groups()
    return proc, int(t.replace("n", "-")), float(f"{v1}.{v2}")


def main():
    CSV.mkdir(parents=True, exist_ok=True)
    areas = cell_areas()
    runs, mix, corners, paths = [], [], [], []
    for run in sorted(RUNS.glob("syn_*")):
        tag = run.name
        mfile = run / "final" / "metrics.json"
        if not mfile.exists():
            print(f"skip {tag}: no final metrics")
            continue
        m = json.loads(mfile.read_text())
        cfg = json.loads((run / "resolved.json").read_text())
        stat = json.loads(next(run.glob("*-yosys-synthesis/reports/stat.json")).read_text())
        by_type = stat["design"]["num_cells_by_type"]
        cats = {}
        for cell, n in by_type.items():
            k = category(cell)
            a = areas.get(cell, 0.0) * n
            cc = cats.setdefault(k, [0, 0.0])
            cc[0] += n
            cc[1] += a
        for k, (n, a) in sorted(cats.items()):
            mix.append({"run": tag, "category": k, "cells": n, "area_um2": round(a, 1)})
        rt = next(run.glob("*-yosys-synthesis/runtime.txt")).read_text().strip()
        row = {
            "run": tag,
            "strategy": cfg["SYNTH_STRATEGY"],
            "target_period_ns": cfg["CLOCK_PERIOD"],
            "cells": stat["design"]["num_cells"],
            "area_um2": round(stat["design"]["area"], 1),
            "flip_flops": cats.get("flip-flops", [0])[0],
            "buffers": cats.get("buffers", [0])[0],
            "synth_runtime": rt,
        }
        for c in ("tt_025C_1v80", "ss_100C_1v60", "ff_n40C_1v95"):
            row[f"setup_ws_{c}"] = round(m[f"timing__setup__ws__corner:nom_{c}"], 4)
            row[f"hold_ws_{c}"] = round(m[f"timing__hold__ws__corner:nom_{c}"], 4)
        row["max_slew_violations"] = m["design__max_slew_violation__count"]
        row["max_fanout_violations"] = m["design__max_fanout_violation__count"]
        row["max_cap_violations"] = m["design__max_cap_violation__count"]
        runs.append(row)

        for rpt in sorted((OUT / "sta_reports" / tag).glob("*.rpt")):
            corner = rpt.stem
            vals = dict(re.findall(r"^METRIC (\S+) (.*)$", rpt.read_text(), re.M))
            if "setup_ws" not in vals:
                print(f"  {tag}/{corner}: no metrics (see report)")
                continue
            proc, temp, volt = corner_info(corner)
            period = float(cfg["CLOCK_PERIOD"])
            r2r = float(vals["r2r_setup_ws"])
            corners.append({
                "run": tag, "strategy": cfg["SYNTH_STRATEGY"], "target_period_ns": period,
                "corner": corner, "process": proc, "temp_C": temp, "voltage_V": volt,
                "setup_ws_ns": round(float(vals["setup_ws"]), 4),
                "setup_tns_ns": round(float(vals["setup_tns"]), 4),
                "r2r_setup_ws_ns": round(r2r, 4),
                "r2r_path_ns": round(period - r2r, 4),
                "fmax_r2r_MHz": round(1000.0 / (period - r2r), 1),
                "hold_ws_ns": round(float(vals["hold_ws"]), 4),
                "hold_tns_ns": round(float(vals["hold_tns"]), 4),
                "r2r_hold_ws_ns": round(float(vals["r2r_hold_ws"]), 4),
                "hold_vio_endpoints": int(vals["hold_vio_endpoints"]),
                "setup_vio_endpoints": int(vals["setup_vio_endpoints"]),
                "power_total_mW": round(float(vals["power_total"]) * 1e3, 4),
                "power_internal_mW": round(float(vals["power_internal"]) * 1e3, 4),
                "power_switching_mW": round(float(vals["power_switching"]) * 1e3, 4),
                "power_leakage_uW": round(float(vals["power_leakage"]) * 1e6, 4),
            })
            paths.append({"run": tag, "corner": corner, "start": vals["r2r_start"],
                          "end": vals["r2r_end"], "arrival_ns": vals["r2r_arrival"]})

    for name, rows in (("synth_runs", runs), ("cell_mix", mix),
                       ("sta_corners", corners), ("critical_paths", paths)):
        if not rows:
            continue
        with open(CSV / f"{name}.csv", "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0]))
            w.writeheader()
            w.writerows(rows)
        print(f"{CSV / name}.csv: {len(rows)} rows")


if __name__ == "__main__":
    main()
