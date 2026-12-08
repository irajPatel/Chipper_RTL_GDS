#!/usr/bin/env python3
"""
run_suite.py - run the shared cocotb suite on one RTL folder with Verilator.

  python3 tests/run_suite.py original_rtl          # all configurations
  python3 tests/run_suite.py synthesizable_rtl -k ring_s8   # name filter
  python3 tests/run_suite.py synthesizable_rtl --waves      # FST waveforms

Every configuration is built in <folder>/sim_build/<cfg>/ and its results
(results.xml, log, transcripts) go to <folder>/results/.

Simulation settings that matter:
  --x-initial unique + +verilator+rand+reset+2 : every register WITHOUT a
  reset or an explicit initial value powers up RANDOM (like silicon), so a
  design that silently relies on FPGA power-up values fails the suite.
"""
import argparse
import os
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

os.environ.setdefault("PYTHONWARNINGS", "ignore")
from cocotb.runner import get_runner  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
TESTS = ROOT / "tests"

# CLK_HZ / BAUD = 16 cycles per UART bit (fast simulation, same logic)
UART = {"CLK_HZ": 1_843_200, "BAUD": 115_200}
DIV = UART["CLK_HZ"] // UART["BAUD"]
TMO_BITS = 12


def configs(rtl: Path):
    files = sorted(p.name for p in rtl.glob("*.sv"))
    sys_top = ("ringsec80_top" if "ringsec80_top.sv" in files
               else "present80_stage2_nexys4_top")
    sys_params = dict(UART, TMO_BITS=TMO_BITS)
    if sys_top == "present80_stage2_nexys4_top":
        sys_params.update(DEB_BITS=4, MEM_FILE=f'"{rtl / "selftest_vectors.mem"}"')
    ring = "test_present80_ring"
    return [
        # name                  toplevel                 parameters                                   test module
        ("ring_s8_d1",          "present80_ring",        {"S": 8, "D": 1},                            ring),
        ("ring_s8_d1_zero_frz", "present80_ring",        {"S": 8, "D": 1, "ZEROIZE": 1, "FREEZE": 1}, ring),
        ("ring_s8_d2",          "present80_ring",        {"S": 8, "D": 2},                            ring),
        ("ring_s4_d1",          "present80_ring",        {"S": 4, "D": 1},                            ring),
        ("ring_dec_s8",         "present80_ring_dec",    {"S": 8},                                    "test_present80_ring_dec"),
        ("ring_dec_s8_zero",    "present80_ring_dec",    {"S": 8, "ZEROIZE": 1},                      "test_present80_ring_dec"),
        ("deckey",              "present80_deckey",      {},                                          "test_present80_deckey"),
        ("encdec",              "present80_ring_encdec", {},                                          "test_present80_ring_encdec"),
        ("secure",              "present80_ring_secure", {"S": 8},                                    "test_present80_ring_secure"),
        ("system",              sys_top,                 sys_params,                                  "test_system"),
    ] + extra_configs(rtl)


def extra_configs(rtl: Path):
    """Design-specific tests that exist only for one folder (listed separately
    in the report; they are NOT part of the shared equivalence suite)."""
    f = rtl.parent / "tests_extra"
    if not f.is_dir():
        return []
    return [(f"extra_{t.stem[5:]}", "ringsec80_top", dict(UART, TMO_BITS=TMO_BITS), t.stem)
            for t in sorted(f.glob("test_*.py"))]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("folder", help="original_rtl or synthesizable_rtl")
    ap.add_argument("-k", default="", help="only configurations whose name contains this")
    ap.add_argument("--waves", action="store_true")
    ap.add_argument("--init", choices=["random", "zero"], default="random",
                    help="power-up value of registers without reset/initial value: "
                         "random = silicon-like (default), zero = FPGA-like (GSR)")
    ap.add_argument("--tag", default="", help="suffix for the results folder")
    a = ap.parse_args()

    base = (ROOT / a.folder).resolve()
    # the cocotb runner builds PYTHONPATH from sys.path
    for d in (str(TESTS), str(base / "tests_extra")):
        if d not in sys.path:
            sys.path.insert(0, d)
    rtl = base / "rtl"
    srcs = sorted(rtl.glob("*.sv"))
    results = base / ("results" + (f"_{a.tag}" if a.tag else ""))
    results.mkdir(exist_ok=True)
    summary = []

    for name, top, params, module in configs(rtl):
        if a.k and a.k not in name:
            continue
        try:
            run_one(a, base, results, name, top, params, module, srcs, summary)
        except (Exception, SystemExit) as e:  # build error or simulator $stop: go on
            summary.append((name, f"(aborted: {type(e).__name__})", "FAIL", ""))

    w = max(len(s[0]) for s in summary) if summary else 10
    lines = [f"# cocotb + Verilator results: {a.folder}  (power-up init: {a.init})", ""]
    lines += [f"{n:<{w}}  {t:<40} {res}" for n, t, res, _ in summary]
    npass = sum(s[2] == "PASS" for s in summary)
    lines += ["", f"TOTAL: {npass}/{len(summary)} passed"]
    txt = "\n".join(lines)
    print(txt)
    if not a.k:
        (results / "SUMMARY.txt").write_text(txt + "\n")
    sys.exit(0 if npass == len(summary) else 1)


def run_one(a, base, results, name, top, params, module, srcs, summary):
        build = base / ("sim_build" + (f"_{a.tag}" if a.tag else "")) / name
        r = get_runner("verilator")
        r.build(
            verilog_sources=srcs,
            hdl_toplevel=top,
            parameters=params,
            build_dir=build,
            build_args=["-Wno-fatal", "-Wno-lint", "-Wno-style", "--x-initial", "unique",
                        "--x-assign", "unique"],
            waves=a.waves,
            always=True,
            log_file=results / f"build_{name}.log",
        )
        env = {"RESULTS_DIR": str(results), "CFG_NAME": name,
               "P_DIV": str(DIV), "P_TMO_BITS": str(TMO_BITS)}
        env.update({f"P_{k}": str(v) for k, v in params.items() if k in ("S", "D", "ZEROIZE", "FREEZE")})
        xml = results / f"results_{name}.xml"
        r.test(
            test_module=module,
            hdl_toplevel=top,
            build_dir=build,
            test_dir=build,
            extra_env=env,
            plusargs=[f"+verilator+rand+reset+{2 if a.init == 'random' else 0}", "+verilator+seed+7"],
            waves=a.waves,
            results_xml=str(xml),
            log_file=results / f"sim_{name}.log",
        )
        for tc in ET.parse(xml).getroot().iter("testcase"):
            ok = tc.find("failure") is None and tc.find("error") is None
            summary.append((name, tc.get("name"), "PASS" if ok else "FAIL",
                            tc.get("sim_time_ns", "")))


if __name__ == "__main__":
    main()
