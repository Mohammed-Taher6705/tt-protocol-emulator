"""
pasm - assembler for the Protocol Emulator ISA v1.0.

    text program in  ->  17-bit-word memory image out, with readable errors.

Usage:
    python pasm.py prog.pasm                    # print a listing
    python pasm.py prog.pasm -o prog.bin -o prog.hex -o prog.json -o prog.lst

Source syntax (see README.md):
    .program uart_tx        ; optional; several programs may share one image
    .origin 8               ; optional load address (default: right after previous program)
    .side_set 1             ; number of side-set bits (0-2) -> shrinks the delay field
    .define BAUD_TICKS 7
    .wrap_target / .wrap    ; zero-cost loop bounds
    label:  mnemonic operands [side N] [delay]   ; comment
"""
from __future__ import annotations

import argparse
import difflib
import json
import re
import sys
from dataclasses import dataclass, field
from typing import Optional

# --------------------------------------------------------------------------
# ISA constants (Protocol Emulator ISA v1.0)
# --------------------------------------------------------------------------
ISA_NAME = "Protocol Emulator ISA v1.0"
WORD_BITS = 17
MAX_PMEM_WORDS = 64        # PC is 6 bits (PMEM_AW = 6)
BYTES_PER_WORD = 3         # WRITE_PMEM sends 3 bytes/word, bits 16:0 right-aligned
BYTE_ORDER = "big"         # ASSUMPTION: first byte = {7'b0, bit16}, last = bits 7:0
MAX_PIN = 18               # protocol pins P0..P18
MAX_FLAG = 3
MAX_SIDE_SET = 2
TAB_WIDTH = 4

JMP_COND = {"always": 0b000, "!x": 0b001, "x--": 0b010, "!y": 0b011,
            "y--": 0b100, "pin": 0b101, "!osre": 0b110, "tmo": 0b111}
JMP_ALIASES = {"x==0": "!x", "y==0": "!y", "osrne": "!osre", "timeout": "tmo"}
WAIT_SRC = {"pin": 0b00, "edge": 0b01, "flag": 0b10}
IN_SRC = {"pins": 0, "x": 1, "y": 2, "null": 3, "isr": 4, "osr": 5}
OUT_DST = {"pins": 0, "x": 1, "y": 2, "null": 3, "pindirs": 4, "pc": 5, "isr": 6, "exec": 7}
# ASSUMPTION: the PDF lists MOV dst without numbers; encoded in listed order.
MOV_DST = {"pins": 0, "x": 1, "y": 2, "exec": 3, "pc": 4, "isr": 5, "osr": 6, "pindirs": 7}
MOV_SRC = {"pins": 0, "x": 1, "y": 2, "null": 3, "status": 4, "isr": 5, "osr": 6, "crc": 7}
FLAG_MODE = {"set": 0b00, "setwait": 0b01, "clear": 0b10}
FLAG_ALIASES = {"wait": "setwait", "set_wait": "setwait", "set-wait": "setwait"}
SET_DST = {"pins": 0, "x": 1, "y": 2, "lc": 3, "pindirs": 4}

OP_JMP, OP_WAIT, OP_IN, OP_OUT, OP_PUSHPULL, OP_MOV, OP_FLAG, OP_SET = range(8)

MNEMONICS = ("jmp", "wait", "in", "out", "push", "pull", "mov", "flag", "set", "nop")
RESERVED = (set(MNEMONICS) | set(JMP_COND) | set(WAIT_SRC) | set(IN_SRC) | set(OUT_DST)
            | set(MOV_DST) | set(MOV_SRC) | set(FLAG_MODE) | set(SET_DST)
            | {"side", "host", "block", "noblock", "iffull", "ifempty", "timeout", "t"})

USAGE = {
    "jmp":  "jmp [!x|x--|!y|y--|pin|!osre|tmo] <label|addr>",
    "wait": "wait <0|1> <pin|edge|flag> <idx> [, timeout]",
    "in":   "in <pins|x|y|null|isr|osr>, <1-16>",
    "out":  "out <pins|x|y|null|pindirs|pc|isr|exec>, <1-16>",
    "push": "push [iffull] [block|noblock]",
    "pull": "pull [ifempty] [block|noblock]",
    "mov":  "mov <dst>, [~|::]<src>      (~ invert, :: bit-reverse)",
    "flag": "flag <set|setwait|clear> <0-3> [, host]",
    "set":  "set <pins|x|y|lc|pindirs>, <0-31>",
    "nop":  "nop                         (alias for 'mov y, y')",
}

# --------------------------------------------------------------------------
# Diagnostics
# --------------------------------------------------------------------------
@dataclass
class Diagnostic:
    severity: str            # "error" | "warning"
    message: str
    line: int                # 1-based
    col: int                 # 1-based
    length: int
    hint: Optional[str] = None
    filename: str = "<input>"
    source: str = ""

    def format(self) -> str:
        out = [f"{self.filename}:{self.line}:{self.col}: {self.severity}: {self.message}"]
        if self.source:
            gutter = f"{self.line:>5} | "
            out.append(gutter + self.source)
            out.append(" " * (len(gutter) - 2) + "| " + " " * (self.col - 1) + "^" * max(1, self.length))
        if self.hint:
            out.append(f"      = hint: {self.hint}")
        return "\n".join(out)


class AsmError(Exception):
    def __init__(self, message: str, col: int = 0, length: int = 1, hint: Optional[str] = None):
        super().__init__(message)
        self.message, self.col, self.length, self.hint = message, col, length, hint


@dataclass
class Tok:
    text: str
    col: int                 # 0-based column in the tab-expanded line

    @property
    def end(self) -> int:
        return self.col + len(self.text)


def err_at(tok: Tok, message: str, hint: Optional[str] = None) -> AsmError:
    return AsmError(message, tok.col, len(tok.text), hint)


def suggest(word: str, options, extra: str = "") -> Optional[str]:
    options = list(options)
    close = difflib.get_close_matches(word.lower(), options, n=1, cutoff=0.5)
    parts = []
    if close:
        parts.append(f"did you mean '{close[0]}'?")
    if extra:
        parts.append(extra)
    return " ".join(parts) or None


# --------------------------------------------------------------------------
# Program model
# --------------------------------------------------------------------------
@dataclass
class Instr:
    prog: "Program"
    addr: int
    line_no: int
    toks: list


@dataclass
class Program:
    name: str
    decl_line: int
    base: Optional[int] = None
    origin_line: int = 0
    side_set: int = 0
    wrap_bottom: Optional[int] = None
    wrap_bottom_line: int = 0
    wrap_top: Optional[int] = None
    wrap_top_line: int = 0
    instrs: list = field(default_factory=list)
    labels: dict = field(default_factory=dict)      # name -> (addr, line)
    overflow_reported: bool = False

    @property
    def length(self) -> int:
        return len(self.instrs)

    @property
    def end(self) -> int:                            # exclusive
        return (self.base or 0) + self.length

    @property
    def eff_wrap_bottom(self) -> int:
        return self.wrap_bottom if self.wrap_bottom is not None else (self.base or 0)

    @property
    def eff_wrap_top(self) -> int:
        return self.wrap_top if self.wrap_top is not None else self.end - 1


@dataclass
class Assembly:
    filename: str
    pmem_words: int
    words: list
    used: list
    programs: list
    diagnostics: list
    lines: dict                                      # addr -> source text

    @property
    def ok(self) -> bool:
        return not any(d.severity == "error" for d in self.diagnostics)

    @property
    def n_used(self) -> int:
        return sum(self.used)

    def image(self, trim: bool = False) -> list:
        if not trim:
            return list(self.words)
        last = max((i for i, u in enumerate(self.used) if u), default=-1)
        return self.words[: last + 1]

    def to_bin(self, trim: bool = False) -> bytes:
        out = bytearray()
        for w in self.image(trim):
            out += w.to_bytes(BYTES_PER_WORD, BYTE_ORDER)
        return bytes(out)

    def to_hex(self, trim: bool = False) -> str:
        """One word per line, 5 hex digits: ready for $readmemh."""
        return "".join(f"{w:05X}\n" for w in self.image(trim))

    def to_json(self, trim: bool = False) -> str:
        progs = []
        for p in self.programs:
            if p.base is None:
                continue
            progs.append({
                "name": p.name, "origin": p.base, "length": p.length, "start": p.base,
                "wrap_bottom": p.eff_wrap_bottom, "wrap_top": p.eff_wrap_top,
                "side_set": p.side_set,
                "labels": {k: v[0] for k, v in p.labels.items()},
            })
        return json.dumps({"isa": ISA_NAME, "word_bits": WORD_BITS,
                           "pmem_words": self.pmem_words, "words_used": self.n_used,
                           "words": self.image(trim), "programs": progs}, indent=2) + "\n"

    def listing(self) -> str:
        out = [f"; {self.filename} -- {ISA_NAME} -- {self.n_used}/{self.pmem_words} words used"]
        for p in self.programs:
            if p.base is None:
                continue
            out.append(f"; program {p.name}: words {p.base}..{p.end - 1}, "
                       f"wrap {p.eff_wrap_bottom}..{p.eff_wrap_top}, side_set {p.side_set}")
        out.append("; addr  word   e op  delay opernd    source")
        for a in range(self.pmem_words):
            if not self.used[a]:
                continue
            w = self.words[a]
            out.append(f"  {a:02d}   {w:05X}   {(w >> 16) & 1} {(w >> 13) & 7:03b} "
                       f"{(w >> 8) & 31:05b} {w & 255:08b}  {self.lines.get(a, '')}")
        return "\n".join(out) + "\n"


# --------------------------------------------------------------------------
# Assembler
# --------------------------------------------------------------------------
TOKEN_RE = re.compile(r"\[|\]|,|[^\s,\[\]]+")
LABEL_RE = re.compile(r"\s*([A-Za-z_]\w*)\s*:")
NUM_RE = re.compile(r"0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*")
ID_RE = re.compile(r"[A-Za-z_]\w*")
COMMENT_RE = re.compile(r";|//")


def tokenize(text: str, offset: int = 0) -> list:
    return [Tok(m.group(), m.start() + offset) for m in TOKEN_RE.finditer(text)]


class Cursor:
    """Walks the operand tokens of one instruction."""

    def __init__(self, toks: list, end_col: int, usage: str):
        self.toks, self.i, self.end_col, self.usage = toks, 0, end_col, usage

    def peek(self) -> Optional[Tok]:
        return self.toks[self.i] if self.i < len(self.toks) else None

    def next(self, what: str) -> Tok:
        t = self.peek()
        if t is None:
            raise AsmError(f"missing {what}", self.end_col, 1, f"usage: {self.usage}")
        self.i += 1
        return t

    def finish(self):
        t = self.peek()
        if t is not None:
            raise err_at(t, f"unexpected '{t.text}'", f"usage: {self.usage}")


class Assembler:
    def __init__(self, text: str, filename: str = "<input>", pmem_words: int = MAX_PMEM_WORDS):
        self.filename = filename
        self.lines = [ln.expandtabs(TAB_WIDTH) for ln in text.splitlines()]
        self.pmem_words = pmem_words
        self.diags: list = []
        self.defines: dict = {}              # name -> (value, line)
        self.programs: list = []
        self.cur: Optional[Program] = None
        self.next_free = 0

    # ---- reporting -------------------------------------------------------
    def report(self, line_no: int, e: AsmError, severity: str = "error"):
        src = self.lines[line_no - 1] if 1 <= line_no <= len(self.lines) else ""
        self.diags.append(Diagnostic(severity, e.message, line_no, e.col + 1, e.length,
                                     e.hint, self.filename, src))

    def line_span(self, line_no: int):
        text = COMMENT_RE.split(self.lines[line_no - 1], 1)[0]
        stripped = text.strip()
        return len(text) - len(text.lstrip()), max(1, len(stripped))

    # ---- program bookkeeping --------------------------------------------
    def current(self, line_no: int) -> Program:
        if self.cur is None:
            self.cur = Program("main", line_no)
            self.programs.append(self.cur)
        return self.cur

    def place(self, prog: Program):
        if prog.base is None:
            prog.base = self.next_free

    def close_program(self):
        if self.cur is not None and self.cur.base is not None:
            self.next_free = self.cur.end

    # ---- expressions -----------------------------------------------------
    def lookup(self, name: str, prog: Optional[Program], tok: Tok, off: int,
               kind: str, extra=()) -> int:
        if name in self.defines:
            return self.defines[name][0]
        if prog is not None and name in prog.labels:
            return prog.labels[name][0]
        cands = list(self.defines) + (list(prog.labels) if prog else []) + list(extra)
        raise AsmError(f"undefined {kind} '{name}'", tok.col + off, len(name),
                       suggest(name, cands) or ("define it with '.define' or as a label"
                                                if prog is None else None))

    def eval_expr(self, tok: Tok, prog: Optional[Program] = None, kind: str = "symbol",
                  extra=()) -> int:
        s, i, total, sign, need = tok.text, 0, 0, 1, True
        bad = AsmError(f"invalid value '{s}'", tok.col, len(s),
                       "use a number (42, 0x2A, 0b101010), a .define name or a label, "
                       "optionally with + or - and no spaces")
        while i < len(s):
            ch = s[i]
            if need:
                if ch in "+-":
                    sign = -sign if ch == "-" else sign
                    i += 1
                    continue
                m = NUM_RE.match(s, i)
                if m:
                    txt = m.group().replace("_", "")
                    val = int(txt, 0) if txt[:2].lower() in ("0x", "0b", "0o") else int(txt, 10)
                else:
                    m = ID_RE.match(s, i)
                    if not m:
                        raise bad
                    val = self.lookup(m.group(), prog, tok, i, kind, extra)
                total += sign * val
                sign, need, i = 1, False, m.end()
            else:
                if ch not in "+-":
                    raise bad
                sign = 1 if ch == "+" else -1
                need, i = True, i + 1
        if need:
            raise bad
        return total

    def ranged(self, tok: Tok, lo: int, hi: int, what: str, prog=None) -> int:
        v = self.eval_expr(tok, prog)
        if not lo <= v <= hi:
            raise err_at(tok, f"{what} {v} out of range ({lo}-{hi})")
        return v

    # ---- pass 1: structure, labels, directives ---------------------------
    def pass1(self):
        for ln, raw in enumerate(self.lines, 1):
            text = COMMENT_RE.split(raw, 1)[0]
            pos = 0
            try:
                while True:
                    m = LABEL_RE.match(text, pos)
                    if not m:
                        break
                    self.define_label(ln, m.group(1), m.start(1))
                    pos = m.end()
                toks = tokenize(text[pos:], pos)
                if not toks:
                    continue
                if toks[0].text.startswith("."):
                    self.directive(ln, toks)
                else:
                    prog = self.current(ln)
                    self.place(prog)
                    addr = prog.base + prog.length
                    prog.instrs.append(Instr(prog, addr, ln, toks))
                    if addr >= self.pmem_words and not prog.overflow_reported:
                        prog.overflow_reported = True
                        raise err_at(toks[0], f"program memory full: word {addr} does not exist "
                                              f"(memory has {self.pmem_words} words, 0-{self.pmem_words - 1})",
                                     "shorten the program, or move it with .origin")
            except AsmError as e:
                self.report(ln, e)
        self.close_program()
        self.check_programs()

    def define_label(self, ln: int, name: str, col: int):
        prog = self.current(ln)
        if name in RESERVED:
            raise AsmError(f"'{name}' is a reserved word and cannot be a label", col, len(name))
        if name in self.defines:
            raise AsmError(f"'{name}' is already a .define (line {self.defines[name][1]})", col, len(name))
        if name in prog.labels:
            raise AsmError(f"label '{name}' already defined on line {prog.labels[name][1]}",
                           col, len(name))
        self.place(prog)
        prog.labels[name] = (prog.base + prog.length, ln)

    def directive(self, ln: int, toks: list):
        name, args = toks[0].text.lower(), [t for t in toks[1:] if t.text != ","]
        known = (".define", ".program", ".origin", ".side_set", ".wrap_target", ".wrap")

        def need(n, usage):
            if len(args) < n:
                raise AsmError(f"missing argument for {name}", toks[-1].end, 1, f"usage: {usage}")
            if len(args) > n:
                raise err_at(args[n], f"unexpected '{args[n].text}'", f"usage: {usage}")

        if name == ".define":
            need(2, ".define NAME value")
            nm = args[0]
            if not ID_RE.fullmatch(nm.text):
                raise err_at(nm, f"'{nm.text}' is not a valid name")
            if nm.text in RESERVED:
                raise err_at(nm, f"'{nm.text}' is a reserved word")
            if nm.text in self.defines:
                raise err_at(nm, f"'{nm.text}' already defined on line {self.defines[nm.text][1]}")
            self.defines[nm.text] = (self.eval_expr(args[1]), ln)
        elif name == ".program":
            need(1, ".program NAME")
            if not ID_RE.fullmatch(args[0].text):
                raise err_at(args[0], f"'{args[0].text}' is not a valid program name")
            if any(p.name == args[0].text for p in self.programs):
                raise err_at(args[0], f"program '{args[0].text}' already exists")
            self.close_program()
            self.cur = Program(args[0].text, ln)
            self.programs.append(self.cur)
        elif name == ".origin":
            need(1, ".origin <address>")
            prog = self.current(ln)
            if prog.instrs or prog.labels or prog.origin_line:
                raise err_at(toks[0], ".origin must come once, before the first label or instruction "
                                      "of a program")
            v = self.ranged(args[0], 0, self.pmem_words - 1, "origin")
            prog.base, prog.origin_line = v, ln
        elif name == ".side_set":
            need(1, ".side_set <0-2>")
            prog = self.current(ln)
            if prog.instrs:
                raise err_at(toks[0], ".side_set must come before the first instruction of a program")
            prog.side_set = self.ranged(args[0], 0, MAX_SIDE_SET, "side-set width")
        elif name == ".wrap_target":
            need(0, ".wrap_target")
            prog = self.current(ln)
            if prog.wrap_bottom is not None:
                raise err_at(toks[0], f".wrap_target already given on line {prog.wrap_bottom_line}")
            self.place(prog)
            prog.wrap_bottom, prog.wrap_bottom_line = prog.base + prog.length, ln
        elif name == ".wrap":
            need(0, ".wrap")
            prog = self.current(ln)
            if prog.wrap_top is not None:
                raise err_at(toks[0], f".wrap already given on line {prog.wrap_top_line}")
            if not prog.instrs:
                raise err_at(toks[0], ".wrap needs at least one instruction before it")
            prog.wrap_top, prog.wrap_top_line = prog.base + prog.length - 1, ln
        else:
            raise err_at(toks[0], f"unknown directive '{toks[0].text}'", suggest(name, known))

    def check_programs(self):
        placed = [p for p in self.programs if p.base is not None and p.length]
        for i, a in enumerate(placed):
            for b in placed[:i]:
                if a.base < b.end and b.base < a.end:
                    ln = a.origin_line or a.decl_line
                    c, n = self.line_span(ln)
                    self.report(ln, AsmError(
                        f"program '{a.name}' (words {a.base}..{a.end - 1}) overlaps "
                        f"'{b.name}' (words {b.base}..{b.end - 1})", c, n,
                        "give it a different .origin"))
                    break
        for p in self.programs:
            if not p.length and p.base is None:
                c, n = self.line_span(p.decl_line)
                self.report(p.decl_line, AsmError(f"program '{p.name}' is empty", c, n),
                            "warning")
                continue
            if p.wrap_bottom is not None and p.wrap_bottom >= p.end:
                c, n = self.line_span(p.wrap_bottom_line)
                self.report(p.wrap_bottom_line, AsmError(".wrap_target has no instruction after it", c, n))
            elif p.length and p.eff_wrap_bottom > p.eff_wrap_top:
                c, n = self.line_span(p.wrap_bottom_line or p.wrap_top_line)
                self.report(p.wrap_bottom_line or p.wrap_top_line, AsmError(
                    f".wrap_target (word {p.eff_wrap_bottom}) is after .wrap (word {p.eff_wrap_top})",
                    c, n))

    # ---- pass 2: encoding --------------------------------------------------
    def pass2(self):
        words, used, src = [0] * self.pmem_words, [False] * self.pmem_words, {}
        for p in self.programs:
            for ins in p.instrs:
                if ins.addr >= self.pmem_words:
                    continue
                used[ins.addr] = True
                src[ins.addr] = self.lines[ins.line_no - 1].strip()
                try:
                    words[ins.addr] = self.encode(ins)
                except AsmError as e:
                    self.report(ins.line_no, e)
        return words, used, src

    def encode(self, ins: Instr) -> int:
        prog, toks = ins.prog, list(ins.toks)
        end_col = toks[-1].end

        delay, delay_tok = 0, None
        if any(t.text == "[" for t in toks):
            i = next(k for k, t in enumerate(toks) if t.text == "[")
            j = next((k for k in range(i + 1, len(toks)) if toks[k].text == "]"), None)
            if j is None:
                raise err_at(toks[i], "missing ']' after delay")
            inner = toks[i + 1:j]
            if len(inner) != 1:
                raise AsmError("delay must be a single value, like [3]", toks[i].col,
                               toks[j].end - toks[i].col)
            delay_tok = inner[0]
            delay = self.eval_expr(delay_tok, prog)
            del toks[i:j + 1]

        side, side_kw, side_tok = None, None, None
        for i, t in enumerate(toks):
            if t.text.lower() == "side":
                if i + 1 >= len(toks) or toks[i + 1].text == ",":
                    raise err_at(t, "'side' needs a value", "e.g. 'side 1'")
                side_kw, side_tok = t, toks[i + 1]
                side = self.eval_expr(side_tok, prog)
                del toks[i:i + 2]
                break

        toks = [t for t in toks if t.text != ","]
        mn, ops = toks[0], toks[1:]
        key = mn.text.lower()
        if key not in MNEMONICS:
            raise err_at(mn, f"unknown instruction '{mn.text}'",
                         suggest(key, MNEMONICS, "valid: " + ", ".join(MNEMONICS)))
        c = Cursor(ops, end_col, USAGE[key])
        opcode, operand, ext = getattr(self, f"enc_{key}")(c, prog)
        c.finish()

        n = prog.side_set
        dmax = (1 << (5 - n)) - 1
        if side_kw is not None and n == 0:
            raise err_at(side_kw, "'side' used but this program has no side-set pins",
                         "add '.side_set 1' (or 2) before the first instruction")
        if side is None and n > 0:
            raise err_at(mn, f"missing 'side' value: this program uses .side_set {n}",
                         f"every instruction must set the side-set pins, e.g. '{mn.text} ... side 0'")
        if side is not None and not 0 <= side < (1 << n):
            raise err_at(side_tok, f"side value {side} does not fit in {n} side-set bit(s) "
                                   f"(0-{(1 << n) - 1})")
        if not 0 <= delay <= dmax:
            hint = ("for longer gaps use 'set x, n' plus a 'jmp x--' loop"
                    if n == 0 else
                    f".side_set {n} leaves {5 - n} delay bit(s); use a 'jmp x--' loop for longer gaps")
            raise err_at(delay_tok, f"delay {delay} out of range (0-{dmax})", hint)
        field = ((side or 0) << (5 - n)) | delay
        return (ext << 16) | (opcode << 13) | (field << 8) | operand

    # ---- per-instruction encoders: return (opcode, operand[7:0], ext bit16) ----
    def choice(self, c: Cursor, table: dict, what: str, aliases=None):
        t = c.next(what)
        k = t.text.lower()
        k = (aliases or {}).get(k, k)
        if k not in table:
            raise err_at(t, f"unknown {what} '{t.text}'",
                         suggest(k, table, "valid: " + ", ".join(table)))
        return table[k], k

    def enc_jmp(self, c, prog):
        t = c.next("jump condition or target")
        k = JMP_ALIASES.get(t.text.lower(), t.text.lower())
        cond = 0
        if k in JMP_COND:
            cond = JMP_COND[k]
            t = c.next("jump target (label or address)")
        try:
            addr = self.eval_expr(t, prog, "label")
        except AsmError:
            close = difflib.get_close_matches(t.text.lower(), list(JMP_COND) + list(JMP_ALIASES),
                                              n=1, cutoff=0.6)
            if close and t.text not in prog.labels:
                raise err_at(t, f"unknown jump condition or label '{t.text}'",
                             f"did you mean the condition '{close[0]}'?")
            raise
        if not 0 <= addr < self.pmem_words:
            raise err_at(t, f"jump target {addr} is outside program memory (0-{self.pmem_words - 1})")
        return OP_JMP, (cond << 5) | (addr & 0x1F), (addr >> 5) & 1

    def enc_wait(self, c, prog):
        t = c.next("polarity (0 or 1)")
        pol = self.eval_expr(t, prog)
        if pol not in (0, 1):
            raise err_at(t, f"polarity must be 0 or 1, got {pol}",
                         "for edges: 1 = rising, 0 = falling")
        src, k = self.choice(c, WAIT_SRC, "wait source")
        t = c.next("index")
        if k == "flag":
            idx = self.ranged(t, 0, MAX_FLAG, "flag index", prog)
        else:
            if re.fullmatch(r"[pP]\d+", t.text):
                t = Tok(t.text[1:], t.col + 1)
            idx = self.ranged(t, 0, MAX_PIN, "pin index", prog)
        ext = 0
        nxt = c.peek()
        if nxt is not None and nxt.text.lower() in ("t", "timeout"):
            c.next("")
            ext = 1
        return OP_WAIT, (pol << 7) | (src << 5) | idx, ext

    def _shift(self, c, prog, table, what):
        sel, _ = self.choice(c, table, what)
        n = self.ranged(c.next("bit count"), 1, 16, "bit count", prog)
        return (sel << 5) | n

    def enc_in(self, c, prog):
        return OP_IN, self._shift(c, prog, IN_SRC, "'in' source"), 0

    def enc_out(self, c, prog):
        return OP_OUT, self._shift(c, prog, OUT_DST, "'out' destination"), 0

    def _pushpull(self, c, is_pull):
        cond_kw, cond, block = ("ifempty" if is_pull else "iffull"), 0, 1
        while c.peek() is not None:
            t = c.next("")
            k = t.text.lower().replace("_", "")
            if k == cond_kw:
                cond = 1
            elif k == "block":
                block = 1
            elif k == "noblock":
                block = 0
            else:
                raise err_at(t, f"unknown option '{t.text}'",
                             f"valid options: {cond_kw}, block, noblock")
        return OP_PUSHPULL, (int(is_pull) << 7) | (cond << 6) | (block << 5), 0

    def enc_push(self, c, prog):
        return self._pushpull(c, False)

    def enc_pull(self, c, prog):
        return self._pushpull(c, True)

    def enc_mov(self, c, prog):
        dst, _ = self.choice(c, MOV_DST, "'mov' destination")
        t = c.next("source")
        op, text, col = 0, t.text, t.col
        for prefix, code in (("::", 2), ("~", 1), ("!", 1)):
            if text.startswith(prefix):
                op, text, col = code, text[len(prefix):], col + len(prefix)
                break
        if op and not text:
            t2 = c.next("source after operator")
            text, col = t2.text, t2.col
        k = text.lower()
        if k not in MOV_SRC:
            raise AsmError(f"unknown 'mov' source '{text}'", col, max(1, len(text)),
                           suggest(k, MOV_SRC, "valid: " + ", ".join(MOV_SRC)))
        return OP_MOV, (dst << 5) | (op << 3) | MOV_SRC[k], 0

    def enc_nop(self, c, prog):
        return OP_MOV, (MOV_DST["y"] << 5) | MOV_SRC["y"], 0

    def enc_flag(self, c, prog):
        mode, _ = self.choice(c, FLAG_MODE, "flag mode", FLAG_ALIASES)
        idx = self.ranged(c.next("flag index"), 0, MAX_FLAG, "flag index", prog)
        host = 0
        nxt = c.peek()
        if nxt is not None:
            if nxt.text.lower() != "host":
                raise err_at(nxt, f"unexpected '{nxt.text}'", "the only option is 'host' (raise HOST_IRQ)")
            c.next("")
            host = 1
        return OP_FLAG, (mode << 6) | (host << 5) | idx, 0

    def enc_set(self, c, prog):
        dst, _ = self.choice(c, SET_DST, "'set' destination")
        data = self.ranged(c.next("value"), 0, 31, "value", prog)
        return OP_SET, (dst << 5) | data, 0

    # ---- driver ------------------------------------------------------------
    def run(self) -> Assembly:
        self.pass1()
        words, used, src = self.pass2()
        self.diags.sort(key=lambda d: (d.line, d.col))
        return Assembly(self.filename, self.pmem_words, words, used,
                        self.programs, self.diags, src)


def assemble(text: str, filename: str = "<input>", pmem_words: int = MAX_PMEM_WORDS) -> Assembly:
    return Assembler(text, filename, pmem_words).run()


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------
def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="pasm", description=f"Assembler for the {ISA_NAME}.")
    ap.add_argument("source", help="assembly file ('-' for stdin)")
    ap.add_argument("-o", "--output", action="append", default=[], metavar="FILE",
                    help="output file; format chosen by extension: .bin .hex .json .lst "
                         "(repeatable). With no -o, a listing is printed.")
    ap.add_argument("--pmem-words", type=int, default=MAX_PMEM_WORDS,
                    help=f"program memory size, 1-{MAX_PMEM_WORDS} (default {MAX_PMEM_WORDS})")
    ap.add_argument("--trim", action="store_true",
                    help="stop the image after the last used word instead of padding to full size")
    args = ap.parse_args(argv)

    if not 1 <= args.pmem_words <= MAX_PMEM_WORDS:
        ap.error(f"--pmem-words must be 1-{MAX_PMEM_WORDS} (PC is 6 bits)")
    exts = {".bin", ".hex", ".mem", ".json", ".lst"}
    for o in args.output:
        if not any(o.lower().endswith(e) for e in exts):
            ap.error(f"cannot tell the format of '{o}': use one of {', '.join(sorted(exts))}")

    try:
        text = sys.stdin.read() if args.source == "-" else open(args.source, encoding="utf-8").read()
    except OSError as e:
        print(f"pasm: cannot read {args.source}: {e.strerror}", file=sys.stderr)
        return 2
    name = "<stdin>" if args.source == "-" else args.source

    asm = assemble(text, name, args.pmem_words)
    for d in asm.diagnostics:
        print(d.format(), file=sys.stderr, end="\n\n")
    errs = sum(d.severity == "error" for d in asm.diagnostics)
    warns = len(asm.diagnostics) - errs
    if errs:
        print(f"pasm: {errs} error(s), {warns} warning(s) - no output written", file=sys.stderr)
        return 1

    if not args.output:
        sys.stdout.write(asm.listing())
    for o in args.output:
        low = o.lower()
        if low.endswith(".bin"):
            open(o, "wb").write(asm.to_bin(args.trim))
        elif low.endswith((".hex", ".mem")):
            open(o, "w").write(asm.to_hex(args.trim))
        elif low.endswith(".json"):
            open(o, "w").write(asm.to_json(args.trim))
        else:
            open(o, "w").write(asm.listing())
        print(f"pasm: wrote {o}", file=sys.stderr)
    print(f"pasm: ok - {asm.n_used}/{asm.pmem_words} words used"
          + (f", {warns} warning(s)" if warns else ""), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
