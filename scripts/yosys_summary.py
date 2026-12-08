#!/usr/bin/env python3
"""Summarize results/yosys_logs/*.log written by yosys_check.sh."""
import re
import sys
from pathlib import Path

out = Path(sys.argv[1] if len(sys.argv) > 1 else "results")
rows = [f"{'folder':<18} {'top':<29} {'reader':<17} {'result':<6} {'FFs':>6} {'cells':>7}  first error"]
for log in sorted((out / "yosys_logs").glob("*.log")):
    folder, top, fe = log.stem.split("__")
    txt = log.read_text(errors="replace")
    ok = "EXIT_CODE 0" in txt
    err = next((l.strip() for l in txt.splitlines() if re.search(r"ERROR|error:", l)), "")
    err = re.sub(r"/\S+/rtl/", "", err)[:100]
    stat = txt[txt.rfind("Printing statistics"):] if ok else ""
    ffs = sum(int(n) for t, n in re.findall(r"^\s+(\S*DFF\S*)\s+(\d+)\s*$", stat, re.M)) if ok else "-"
    cm = re.findall(r"^\s+(\d+)\s+cells\s*$|Number of cells:\s+(\d+)", stat, re.M)
    cells = next((a or b for a, b in reversed(cm)), "-") if ok else "-"
    rows.append(f"{folder:<18} {top:<29} {fe:<17} {'PASS' if ok else 'FAIL':<6} {ffs:>6} {cells:>7}  {err}")
ver = re.search(r"Yosys (\d+\.\d+)", (out / "yosys_logs").glob("*.log").__next__().read_text())
txt = f"# Yosys {ver.group(1) if ver else '?'} from the LibreLane image: read + elaborate + generic synth\n" + "\n".join(rows)
print(txt)
(out / "yosys_check.txt").write_text(txt + "\n")
