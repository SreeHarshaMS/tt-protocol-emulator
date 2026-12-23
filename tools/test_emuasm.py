#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026
# SPDX-License-Identifier: Apache-2.0
"""Checks the assembler and the firmware sources.

1. Every firmware/*.s, assembled at the parameters in dv/ref/<name>_<P><value>.hex, must give exactly
   the words that the SystemVerilog generator (dv/emu_fw_pkg.sv, verified by the dv/ testbenches on
   RTL and gates) produced. So the assembly sources are the verified programs.
2. disassemble() then assemble() of every reference image gives the same words (round trip).
3. Errors are reported for bad input.

    python tools/test_emuasm.py          (exit code 0 = pass)
"""

import glob
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
from emuasm import AsmError, assemble, disassemble, read_hex  # noqa: E402


def check_all(log=print):
    fails = 0
    refs = sorted(glob.glob(os.path.join(ROOT, "dv", "ref", "*.hex")))
    assert refs, "no reference images in dv/ref"
    for ref in refs:
        base = os.path.splitext(os.path.basename(ref))[0]
        m = re.match(r"^(.*?)(?:_([A-Z])(\d+))?$", base)
        name, pname, pval = m.group(1), m.group(2), m.group(3)
        params = {pname: int(pval)} if pname else {}
        src = os.path.join(ROOT, "firmware", name + ".s")
        want = read_hex(ref)
        got, n = assemble(open(src).read(), params, len(want))
        if got != want:
            fails += 1
            diff = [i for i in range(len(want)) if got[i] != want[i]]
            log(f"FAIL {base}: first difference at word {diff[0]}: "
                f"{got[diff[0]]:04x} ({disassemble(got[diff[0]])}) vs {want[diff[0]]:04x} ({disassemble(want[diff[0]])})")
        else:
            log(f"ok   {base:<12} {n:3d} words identical to the verified image")
        text = "\n".join(disassemble(w) for w in want)
        back, _ = assemble(text, {}, len(want))
        if back != want:
            fails += 1
            log(f"FAIL {base}: disassembly does not assemble back to the same words")

    bad = ["wait 5000", "set 8, 1", "jmp nowhere", "frob 1", "out 0, middle", "x: nop\nx: nop",
           "jmp x>y, 0", "loadx 256", "djnz z, 0"]
    for src in bad:
        try:
            assemble(src)
        except AsmError:
            continue
        fails += 1
        log(f"FAIL no error for {src!r}")
    try:
        assemble("nop\n" * 65)
        fails += 1
        log("FAIL a 65-word program was accepted for a 64-word image")
    except AsmError:
        pass
    log(f"{len(refs)} reference images, {len(bad) + 1} error cases")
    return fails


if __name__ == "__main__":
    f = check_all()
    print("EMUASM PASS" if f == 0 else f"EMUASM FAIL ({f})")
    sys.exit(1 if f else 0)
