#!/usr/bin/env python3
"""
collect_pd.py - organise one LibreLane run into the stage folders and write CSVs.

  python3 scripts/collect_pd.py [run_tag]          (default: pnr)

1. Copies every step's logs, reports, COMMANDS, config and metrics into
       02_synthesis_sta/ 03_floorplan/ 04_placement/ 05_routing/   -> librelane_steps/<NN-step>/
   plus the DEF of the steps that change the layout, the final GDS/DEF/SPEF/netlist.
   (.odb databases stay in runs/<tag>/: they are binary and re-creatable.)
2. Writes CSVs (physical_design/csv/):
       flow_steps.csv     one row per step: runtime, cells, area, utilisation (metrics after the step)
       librelane_sta.csv  every LibreLane STA step x its corners (setup/hold WS/TNS, violators, skew)
       stage_sta.csv      our own OpenROAD STA: stage x 16 corners (x 3 RC at sign-off)
       cell_classes.csv   instance count/area by class after each layout step
       signoff.csv        DRC / LVS / antenna / wirelength / IR-drop / power of the final design
"""
import csv
import json
import re
import shutil
import sys
from pathlib import Path

PD = Path(__file__).resolve().parent.parent
TAG = sys.argv[1] if len(sys.argv) > 1 else "pnr"
RUN = PD / "runs" / TAG
CSV = PD / "csv"
TOP = "ringsec80_top"

# stage by position in the flow: a stage starts at its first step and lasts until the next one
BOUNDARIES = [("openroad-floorplan", "03_floorplan"), ("openroad-globalplacement", "04_placement"),
              ("openroad-globalrouting", "05_routing")]
_STAGE_CACHE = {}
# DEFs worth keeping (the layout after that step)
KEEP_DEF = {"openroad-floorplan", "openroad-tapendcapinsertion", "openroad-generatepdn",
            "odb-customioplacement", "openroad-globalplacement", "openroad-repairdesignpostgpl",
            "openroad-detailedplacement", "openroad-cts", "openroad-resizertimingpostcts",
            "openroad-globalrouting", "openroad-detailedrouting", "openroad-fillinsertion"}
KEEP_EXT = {".abc", ".sdc", ".dot", ".log", ".rpt", ".json", ".txt", ".tcl", ".csv", ".drc", ".xml", ".tr", ".lef", ".spice", ".out"}
BIG = 3_000_000          # text files above this are truncated (head + tail) in the stage folders
SKIP_FILES = re.compile(r"^(_env|process_stats)|\.process_stats\.json$|^state_in\.json$")


def stage_of(name):
    return _STAGE_CACHE.get(name, "05_routing")


def assign_stages(all_steps):
    stage = "02_synthesis_sta"
    for _, name, _ in all_steps:
        for first, st in BOUNDARIES:
            if name == first:
                stage = st
        _STAGE_CACHE[name] = stage


def steps():
    out = []
    for d in sorted(RUN.iterdir()):
        m = re.match(r"^(\d+)-(.+)$", d.name)
        if d.is_dir() and m:
            out.append((int(m.group(1)), m.group(2), d))
    return out


def copy_step(num, name, d):
    dst = PD / stage_of(name) / "librelane_steps" / d.name
    if dst.exists():
        shutil.rmtree(dst)
    base = re.sub(r"-\d+$", "", name)
    for f in d.rglob("*"):
        if not f.is_file() or SKIP_FILES.search(f.name):
            continue
        keep = f.suffix in KEEP_EXT or f.name in ("COMMANDS",) \
            or (f.suffix == ".def" and base in KEEP_DEF) \
            or (f.name.endswith(".nl.v") and base == "yosys-synthesis")
        if f.suffix == ".json" and f.stat().st_size > 5e6:
            keep = False
        if f.suffix == ".dot" and f.stat().st_size > 1e6:
            keep = False
        if keep:
            t = dst / f.relative_to(d)
            t.parent.mkdir(parents=True, exist_ok=True)
            if f.stat().st_size > BIG and f.suffix in (".log", ".rpt", ".spice", ".drc", ".xml"):
                lines = f.read_text(errors="replace").splitlines()
                t.write_text("\n".join(lines[:1500]) + f"\n\n... [{len(lines) - 3000} lines cut by collect_pd.py;"
                             f" full file: {f.relative_to(PD)}] ...\n\n" + "\n".join(lines[-1500:]) + "\n")
            else:
                shutil.copy2(f, t)


def copy_final():
    fin = RUN / "final"
    dst = PD / "05_routing" / "final"
    if dst.exists():
        shutil.rmtree(dst)
    for sub in ("gds", "def", "spef", "nl", "pnl", "sdc", "lef", "lib", "metrics.json", "metrics.csv"):
        p = fin / sub
        if p.is_dir():
            shutil.copytree(p, dst / sub)
        elif p.is_file():
            dst.mkdir(parents=True, exist_ok=True)
            shutil.copy2(p, dst / sub)
    for f in ("flow.log", "warning.log", "error.log", "resolved.json"):
        if (RUN / f).exists():
            shutil.copy2(RUN / f, PD / "logs" / f"{TAG}_{f}")


def metrics(d):
    p = d / "state_out.json"
    return json.loads(p.read_text())["metrics"] if p.exists() else {}


def runtime(d):
    p = d / "runtime.txt"
    if not p.exists():
        return ""
    h, m, s = p.read_text().strip().split(":")
    return round(int(h) * 3600 + int(m) * 60 + float(s), 1)


def write(name, rows):
    if not rows:
        print("  (no rows for", name, ")")
        return
    keys = []
    for r in rows:
        keys += [k for k in r if k not in keys]
    with open(CSV / name, "w", newline="") as fh:
        w = csv.DictWriter(fh, keys)
        w.writeheader()
        w.writerows(rows)
    print(f"  csv/{name}: {len(rows)} rows")


def corner_info(c):
    m = re.match(r"(tt|ss|ff)_(n?\d+)C_(\d)v(\d+)", c)
    p, t, v1, v2 = m.groups()
    return p, int(t.replace("n", "-")), float(f"{v1}.{v2}")


def parse_rpt(path):
    m = {}
    for line in path.read_text(errors="replace").splitlines():
        if line.startswith("METRIC "):
            _, k, v = line.split(" ", 2)
            try:
                m[k] = float(v)
            except ValueError:
                m[k] = v
    txt = path.read_text(errors="replace")
    for kind in ("setup", "hold"):
        v = re.findall(rf"^\s*(-?[\d.]+)\s+{kind} skew", txt, re.M)
        if v:
            m[f"skew_{kind}_incl_uncertainty"] = float(v[0])
        # pure clock-tree skew = source latency - target latency (without uncertainty / CRPR)
    lat = re.findall(r"^\s*(-?[\d.]+) source latency.*\n\s*(-?[\d.]+) target latency", txt, re.M)
    if lat:
        m["clock_latency_max"] = max(float(a) for a, b in lat)
        m["tree_skew_setup"] = round(float(lat[0][0]) + float(lat[0][1]), 4)
    return m


def main():
    CSV.mkdir(exist_ok=True)
    (PD / "logs").mkdir(exist_ok=True)
    for st in ("02_synthesis_sta", "03_floorplan", "04_placement", "05_routing"):
        shutil.rmtree(PD / st / "librelane_steps", ignore_errors=True)   # no leftovers from older runs
    all_steps = steps()
    assign_stages(all_steps)
    print(f"run {RUN.name}: {len(all_steps)} steps")
    for num, name, d in all_steps:
        copy_step(num, name, d)
    if (RUN / "final").exists():
        copy_final()

    flow, sta, classes = [], [], []
    prev = {}
    for num, name, d in all_steps:
        m = metrics(d)
        flow.append({
            "step": num, "name": name, "stage": stage_of(name), "runtime_s": runtime(d),
            "instances": m.get("design__instance__count"),
            "stdcell_area_um2": m.get("design__instance__area__stdcell", m.get("design__instance__area")),
            "utilization_pct": round(100 * m["design__instance__utilization"], 2) if "design__instance__utilization" in m else "",
            "die_area_um2": m.get("design__die__area"), "core_area_um2": m.get("design__core__area"),
            "wirelength_um": m.get("route__wirelength", ""),
            "drc_errors": m.get("route__drc_errors", ""),
        })
        if "sta" in name:
            # which corners did this step really analyse? multi-corner steps write one
            # sub-folder per corner; mid-PnR steps analyse only DEFAULT_CORNER and the other
            # corners' metrics are just carried over from earlier steps.
            done = {p.name for p in d.iterdir() if p.is_dir() and re.match(r"^(nom|min|max)_", p.name)}
            if not done:
                done = {json.loads((RUN / "resolved.json").read_text()).get("DEFAULT_CORNER", "nom_tt_025C_1v80")}
            for k in m:
                c = re.match(r"timing__setup__ws__corner:(.+)$", k)
                if not c or c.group(1) not in done:
                    continue
                corner = c.group(1)
                g = lambda key: m.get(f"{key}__corner:{corner}", "")
                sta.append({
                    "step": num, "name": name, "corner": corner,
                    "setup_ws": g("timing__setup__ws"), "setup_tns": g("timing__setup__tns"),
                    "setup_r2r_ws": g("timing__setup_r2r__ws"), "setup_vio": g("timing__setup_vio__count"),
                    "hold_ws": g("timing__hold__ws"), "hold_tns": g("timing__hold__tns"),
                    "hold_r2r_ws": g("timing__hold_r2r__ws"), "hold_vio": g("timing__hold_vio__count"),
                    "skew_setup": g("clock__skew__worst_setup"), "skew_hold": g("clock__skew__worst_hold"),
                    "slew_vio": g("design__max_slew_violation__count"),
                    "cap_vio": g("design__max_cap_violation__count"),
                    "fanout_vio": g("design__max_fanout_violation__count"),
                })
        cls = {k.split("class:")[1]: v for k, v in m.items() if k.startswith("design__instance__count__class:")}
        if cls and cls != prev:
            row = {"step": num, "name": name}
            for c, v in sorted(cls.items()):
                row[f"count:{c}"] = v
                row[f"area:{c}"] = m.get(f"design__instance__area__class:{c}", "")
            classes.append(row)
            prev = cls

    stage_rows = []
    for stage, folder in (("pre", "02_synthesis_sta/sta"), ("place", "04_placement/sta_post_place"),
                          ("cts", "04_placement/sta_post_cts"), ("route", "05_routing/sta_signoff")):
        for rpt in sorted((PD / folder).glob("*.rpt")):
            corner, _, rc = rpt.stem.partition("__")
            m = parse_rpt(rpt)
            if "setup_ws" not in m:
                print("  WARNING: no metrics in", rpt.relative_to(PD))
                continue
            p, t, v = corner_info(corner)
            period = 20.0
            row = {"stage": stage, "corner": corner, "rc": rc or "-", "process": p, "temp_C": t, "vdd_V": v}
            row.update(m)
            row["fmax_r2r_MHz"] = round(1000.0 / (period - m["r2r_setup_ws"]), 1)
            stage_rows.append(row)

    fm = json.loads((RUN / "final" / "metrics.json").read_text()) if (RUN / "final" / "metrics.json").exists() else {}
    keys = ("design__die__area", "design__core__area", "design__instance__count", "design__instance__area",
            "design__instance__utilization", "route__wirelength", "route__drc_errors", "route__vias",
            "magic__drc_error__count", "klayout__drc_error__count", "design__lvs_error__count",
            "design__lvs_device_difference__count", "design__lvs_net_difference__count",
            "antenna__violating__nets", "antenna__violating__pins", "route__antenna_violation__count",
            "design__xor_difference__count", "design__illegal_overlap__count", "design__disconnected_pin__count",
            "ir__voltage__worst", "ir__drop__worst", "ir__drop__avg", "power__total", "power__internal__total",
            "power__switching__total", "power__leakage__total", "timing__setup__ws", "timing__hold__ws",
            "timing__setup__tns", "timing__hold__tns", "timing__setup_vio__count", "timing__hold_vio__count",
            "clock__skew__worst_setup", "clock__skew__worst_hold",
            "design__max_slew_violation__count", "design__max_cap_violation__count",
            "design__max_fanout_violation__count")
    signoff = [{"metric": k, "value": fm[k]} for k in keys if k in fm]

    # every completed run side by side (iteration history)
    iters = []
    for r in sorted((PD / "runs").iterdir()):
        mf = r / "final" / "metrics.json"
        if not mf.exists():
            continue
        fmr = json.loads(mf.read_text())
        row = {"run": r.name}
        for k in keys:
            if k in fmr:
                row[k] = fmr[k]
        for k, v in fmr.items():   # per-corner post-route slack and slew at the 9 LibreLane corners
            if re.match(r"(timing__(setup|hold)__ws|design__max_slew_violation__count)__corner:", k):
                row[k] = v
        iters.append(row)
    write("iterations.csv", iters)
    write("flow_steps.csv", flow)
    write("librelane_sta.csv", sta)
    write("cell_classes.csv", classes)
    write("stage_sta.csv", stage_rows)
    write("signoff.csv", signoff)


if __name__ == "__main__":
    main()
