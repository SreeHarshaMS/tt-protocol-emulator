#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026
# SPDX-License-Identifier: Apache-2.0
"""emuasm: assembler and disassembler for the programmable protocol emulator.

    python emuasm.py prog.s                  write prog.hex (64 words, one 4-digit hex word per line)
    python emuasm.py prog.s -D T=160 -o x.hex  override a .param
    python emuasm.py prog.s -l               also print a listing
    python emuasm.py -d prog.hex             disassemble

Source syntax (one instruction per line, case-insensitive, ';' or '#' starts a comment):

    .param T = 40          ; a constant that -D NAME=value can override
    .equ   HALF = T / 2    ; a constant (integer arithmetic: + - * / % << >> & | ^ ( ))
    label:                 ; labels can also share a line with an instruction

    nop                    | halt | pull | push | outx
    set   pin, 0|1         ; output register of a pin
    oe    pin, 0|1         ; output enable of a pin
    wait  n                ; takes n+1 clocks, n = 0..4095
    loadx v  /  loady v    ; v = 0..255
    djnz  label  /  djnz y, label
    jmp   [cond,] label    ; cond: x==y  x!=y  x==0  x!=0  osr7  osr0
    jpin  pin, 0|1, label  ; jump if the synchronised input pin has this level
    out   pin, msb|lsb [, crc]    ; push-pull bit from OSR
    outd  pin, msb|lsb [, crc]    ; open-drain bit from OSR
    in    pin, msb|lsb [, crc]    ; shift the pin into ISR
    crc   sub, v           ; sub: lo hi poly_lo poly_hi width osr_hi osr_lo isr_hi isr_lo
    .word v                ; a raw 16-bit word

Every instruction is one clock except `wait n` (n+1) and a pull/push that waits for its FIFO.
The same functions are importable: assemble(text, params, words) -> (image, used words), disassemble(word).
"""

import argparse
import ast
import operator
import re
import sys

OPS = {"nop": 0x0, "set": 0x1, "wait": 0x2, "loadx": 0x3, "loady": 0x3, "djnz": 0x4, "jmp": 0x5,
       "jpin": 0x6, "out": 0x7, "in": 0x8, "pull": 0x9, "push": 0xA, "oe": 0xB, "outx": 0xC,
       "outd": 0xD, "crc": 0xE, "halt": 0xF}
CONDS = {"always": 0, "x==y": 1, "x!=y": 2, "x==0": 3, "x!=0": 4, "osr7": 5, "osr0": 6}
CRC_SUBS = {"lo": 0, "hi": 1, "poly_lo": 2, "poly_hi": 3, "width": 4,
            "osr_hi": 6, "osr_lo": 7, "isr_hi": 8, "isr_lo": 9}
MEM_WORDS = 128

_BIN = {ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul,
        ast.Div: operator.floordiv, ast.FloorDiv: operator.floordiv, ast.Mod: operator.mod,
        ast.LShift: operator.lshift, ast.RShift: operator.rshift, ast.BitAnd: operator.and_,
        ast.BitOr: operator.or_, ast.BitXor: operator.xor}


class AsmError(Exception):
    pass


def _eval(expr, names):
    """Integer expression with names; '/' is integer division (as in Verilog)."""
    try:
        tree = ast.parse(expr.strip(), mode="eval")
    except SyntaxError:
        raise AsmError(f"bad expression '{expr}'")

    def ev(n):
        if isinstance(n, ast.Expression):
            return ev(n.body)
        if isinstance(n, ast.Constant) and isinstance(n.value, int):
            return n.value
        if isinstance(n, ast.Name):
            key = n.id.lower()
            if key not in names:
                raise AsmError(f"unknown name '{n.id}'")
            return names[key]
        if isinstance(n, ast.BinOp) and type(n.op) in _BIN:
            return _BIN[type(n.op)](ev(n.left), ev(n.right))
        if isinstance(n, ast.UnaryOp) and isinstance(n.op, (ast.USub, ast.UAdd)):
            v = ev(n.operand)
            return -v if isinstance(n.op, ast.USub) else v
        raise AsmError(f"unsupported expression '{expr}'")

    return ev(tree)


def _split_args(s):
    return [a.strip() for a in s.split(",")] if s.strip() else []


def _range(v, lo, hi, what, line):
    if not lo <= v <= hi:
        raise AsmError(f"line {line}: {what} {v} out of range {lo}..{hi}")
    return v


def _bitorder(a, line):
    a = a.lower()
    if a in ("msb", "1"):
        return 1
    if a in ("lsb", "0"):
        return 0
    raise AsmError(f"line {line}: expected msb or lsb, got '{a}'")


def assemble(text, params=None, words=64):
    """Assemble source text. params overrides .param values. Returns `words` words (NOP padded)."""
    params = {k.lower(): v for k, v in (params or {}).items()}
    names = {}
    stmts = []          # (line number, mnemonic, args, address)
    labels = {}
    pc = 0
    for lineno, raw in enumerate(text.splitlines(), 1):
        line = re.split(r"[;#]", raw, maxsplit=1)[0].strip()
        while True:                                   # leading labels
            m = re.match(r"^([A-Za-z_][\w]*)\s*:(?!=)", line)
            if not m:
                break
            name = m.group(1).lower()
            if name in labels or name in names:
                raise AsmError(f"line {lineno}: '{m.group(1)}' defined twice")
            labels[name] = pc
            line = line[m.end():].strip()
        if not line:
            continue
        m = re.match(r"^\.(param|equ)\s+([A-Za-z_]\w*)\s*=?\s*(.+)$", line, re.I)
        if m:
            kind, name, expr = m.group(1).lower(), m.group(2).lower(), m.group(3)
            if kind == "param" and name in params:
                names[name] = params[name]
            else:
                names[name] = _eval(expr, {**names, **labels})
            continue
        parts = line.split(None, 1)
        mnem = parts[0].lower()
        args = _split_args(parts[1] if len(parts) > 1 else "")
        if mnem != ".word" and mnem not in OPS:
            raise AsmError(f"line {lineno}: unknown instruction '{parts[0]}'")
        stmts.append((lineno, mnem, args, pc))
        pc += 1
    unused = set(params) - set(names)
    if unused:
        raise AsmError(f"-D for unknown .param: {', '.join(sorted(unused))}")
    if pc > MEM_WORDS or pc > words:
        raise AsmError(f"program is {pc} words, the image holds {min(words, MEM_WORDS)}")

    allnames = {**names, **labels}
    out = []
    for lineno, mnem, args, addr in stmts:
        def val(a):
            try:
                return _eval(a, allnames)
            except AsmError as e:
                raise AsmError(f"line {lineno}: {e}")

        def need(n):
            if len(args) not in (n if isinstance(n, tuple) else (n,)):
                raise AsmError(f"line {lineno}: '{mnem}' takes {n} operand(s), got {len(args)}")

        def target(a):
            return _range(val(a), 0, MEM_WORDS - 1, "address", lineno)

        if mnem == ".word":
            need(1)
            out.append(_range(val(args[0]), 0, 0xFFFF, "word", lineno))
            continue
        op = OPS[mnem] << 12
        if mnem in ("nop", "halt", "pull", "push", "outx"):
            need(0)
            w = op
        elif mnem in ("set", "oe"):
            need(2)
            w = op | (_range(val(args[1]), 0, 1, "level", lineno) << 3) | _range(val(args[0]), 0, 7, "pin", lineno)
        elif mnem == "wait":
            need(1)
            w = op | _range(val(args[0]), 0, 4095, "wait", lineno)
        elif mnem in ("loadx", "loady"):
            need(1)
            w = op | ((mnem == "loady") << 8) | _range(val(args[0]), 0, 255, "value", lineno)
        elif mnem == "djnz":
            need((1, 2))
            ysel = 0
            if len(args) == 2:
                if args[0].lower() not in ("x", "y"):
                    raise AsmError(f"line {lineno}: djnz counter must be x or y")
                ysel = args[0].lower() == "y"
            w = op | (ysel << 8) | target(args[-1])
        elif mnem == "jmp":
            need((1, 2))
            cond = 0
            if len(args) == 2:
                c = args[0].lower().replace(" ", "")
                if c not in CONDS:
                    raise AsmError(f"line {lineno}: unknown jump condition '{args[0]}'")
                cond = CONDS[c]
            w = op | (cond << 8) | target(args[-1])
        elif mnem == "jpin":
            need(3)
            w = (op | (_range(val(args[1]), 0, 1, "level", lineno) << 10)
                 | (_range(val(args[0]), 0, 7, "pin", lineno) << 7) | target(args[2]))
        elif mnem in ("out", "outd", "in"):
            need((2, 3))
            crc = 0
            if len(args) == 3:
                if args[2].lower() != "crc":
                    raise AsmError(f"line {lineno}: third operand must be 'crc'")
                crc = 1
            w = op | (crc << 4) | (_bitorder(args[1], lineno) << 3) | _range(val(args[0]), 0, 7, "pin", lineno)
        elif mnem == "crc":
            need(2)
            sub = args[0].lower()
            if sub not in CRC_SUBS:
                raise AsmError(f"line {lineno}: unknown crc operation '{args[0]}'")
            w = op | (CRC_SUBS[sub] << 8) | _range(val(args[1]), 0, 255, "value", lineno)
        out.append(w)
    return out + [0] * (words - len(out)), len(out)


def disassemble(w):
    op, f = w >> 12, w & 0xFFF
    pin, a7 = w & 7, w & 0x7F
    if op == 0x0:
        return "nop" if f == 0 else f".word 0x{w:04x}"
    if op == 0x1:
        return f"set   {pin}, {(w >> 3) & 1}"
    if op == 0x2:
        return f"wait  {f}"
    if op == 0x3:
        return f"{'loady' if (w >> 8) & 1 else 'loadx'} {w & 0xFF}"
    if op == 0x4:
        return f"djnz  {'y, ' if (w >> 8) & 1 else ''}{a7}"
    if op == 0x5:
        c = (w >> 8) & 7
        name = {v: k for k, v in CONDS.items()}.get(c, str(c))
        return f"jmp   {a7}" if c == 0 else f"jmp   {name}, {a7}"
    if op == 0x6:
        return f"jpin  {(w >> 7) & 7}, {(w >> 10) & 1}, {a7}"
    if op in (0x7, 0x8, 0xD):
        m = {0x7: "out", 0x8: "in", 0xD: "outd"}[op]
        return f"{m:<5} {pin}, {'msb' if (w >> 3) & 1 else 'lsb'}{', crc' if (w >> 4) & 1 else ''}"
    if op == 0xB:
        return f"oe    {pin}, {(w >> 3) & 1}"
    if op == 0xE:
        name = {v: k for k, v in CRC_SUBS.items()}.get((w >> 8) & 0xF, str((w >> 8) & 0xF))
        return f"crc   {name}, 0x{w & 0xFF:02x}"
    return {0x9: "pull", 0xA: "push", 0xC: "outx", 0xF: "halt"}[op]


def read_hex(path):
    return [int(t, 16) for t in open(path).read().split()]


def main(argv=None):
    ap = argparse.ArgumentParser(description="Assembler for the programmable protocol emulator")
    ap.add_argument("source", help="assembly source (.s), or a .hex file with -d")
    ap.add_argument("-o", "--output", help="output .hex (default: source name with .hex)")
    ap.add_argument("-D", dest="defs", action="append", default=[], metavar="NAME=VALUE",
                    help="override a .param")
    ap.add_argument("-w", "--words", type=int, default=64, choices=(64, 128),
                    help="image size in words (default 64)")
    ap.add_argument("-l", "--listing", action="store_true", help="print a listing")
    ap.add_argument("-d", "--disassemble", action="store_true", help="disassemble a .hex file")
    a = ap.parse_args(argv)

    if a.disassemble:
        words = read_hex(a.source)
        last = max([i for i, w in enumerate(words) if w] or [0])
        for i, w in enumerate(words[:last + 1]):
            print(f"{i:3d}  {w:04x}  {disassemble(w)}")
        return 0

    params = {}
    for d in a.defs:
        k, _, v = d.partition("=")
        params[k.strip()] = int(v, 0)
    try:
        words, n = assemble(open(a.source).read(), params, a.words)
    except AsmError as e:
        print(f"{a.source}: {e}", file=sys.stderr)
        return 1
    out = a.output or re.sub(r"\.\w+$", "", a.source) + ".hex"
    with open(out, "w", newline="\n") as f:
        f.write("".join(f"{w:04x}\n" for w in words))
    if a.listing:
        for i, w in enumerate(words[:n]):
            print(f"{i:3d}  {w:04x}  {disassemble(w)}")
    print(f"{out}: {n} of {a.words} words", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
