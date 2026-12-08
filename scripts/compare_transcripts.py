#!/usr/bin/env python3
"""compare_transcripts.py - functional-equivalence check between the two runs.

Every shared test writes a transcript (results/transcript_<cfg>_<test>.json)
of what came out of the design: for the cores this is CYCLE-ACCURATE (accept
cycle of every block, output cycle + value of every result); for the system
top it is the list of UART answers (the two tops have different self-test
lengths, so only the values are compared).

  python3 scripts/compare_transcripts.py [ORIG_RESULTS] [SYNTH_RESULTS]
"""
import json
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
a = Path(sys.argv[1]) if len(sys.argv) > 1 else root / "original_rtl" / "results"
b = Path(sys.argv[2]) if len(sys.argv) > 2 else root / "synthesizable_rtl" / "results"
fa = {p.name for p in a.glob("transcript_*.json")}
fb = {p.name for p in b.glob("transcript_*.json")}
lines, bad = [], 0
for n in sorted(fa | fb):
    if n not in fa or n not in fb:
        lines.append(f"MISSING  {n} (only in {'original' if n in fa else 'synthesizable'})")
        bad += 1
        continue
    ja, jb = json.loads((a / n).read_text()), json.loads((b / n).read_text())
    events = sum(len(e[-1]) if isinstance(e[-1], list) else 1 for e in ja)
    same = ja == jb
    bad += not same
    lines.append(f"{'IDENTICAL' if same else 'DIFFERENT'}  {n[11:-5]:<55} {events:>6} events")
lines.append("")
lines.append(f"{len(fa & fb) - (bad - len(fa ^ fb))}/{len(fa | fb)} transcripts identical")
txt = "\n".join(lines)
print(txt)
(root / "results").mkdir(exist_ok=True)
(root / "results" / "equivalence.txt").write_text(txt + "\n")
sys.exit(1 if bad else 0)
