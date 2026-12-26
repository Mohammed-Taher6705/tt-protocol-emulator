"""Run with:  python -m pytest test_pasm.py -q"""
import json
import pathlib

import pytest

from pasm import assemble, main

EX = pathlib.Path(__file__).parent / "examples"


def one(line, side_set=0):
    """Assemble a single instruction and return its word."""
    src = (f".side_set {side_set}\n" if side_set else "") + line + "\n"
    a = assemble(src)
    assert a.ok, [d.format() for d in a.diagnostics]
    return a.words[0]


def errors(src, **kw):
    a = assemble(src, **kw)
    return [d for d in a.diagnostics if d.severity == "error"]


# ---- encodings (hand-checked against the ISA PDF) --------------------------
@pytest.mark.parametrize("line,word", [
    ("set pins, 0 [6]", 0xE600),
    ("set x, 7", 0xE027),
    ("set lc, 5", 0xE065),
    ("set pindirs, 31", 0xE09F),
    ("out pins, 1", 0x6001),
    ("in null, 8", 0x4068),
    ("in pins, 16", 0x4010),             # n=16 is encoded directly
    ("pull block", 0x80A0),
    ("pull ifempty noblock", 0x80C0),
    ("push block", 0x8020),
    ("push iffull", 0x8060),             # block is the default
    ("mov x, ~y", 0xA02A),
    ("mov x, ::y", 0xA032),
    ("mov x, crc", 0xA027),
    ("nop", 0xA042),                     # alias for mov y, y
    ("flag set 0, host", 0xC020),
    ("flag clear 3", 0xC083),
    ("flag setwait 1", 0xC041),
    ("wait 0 pin 14", 0x200E),
    ("wait 1 edge 3", 0x20A3),
    ("wait 1 flag 2", 0x20C2),
    ("wait 1 pin 6, T", 0x12086),        # timeout bit lives in bit 16
])
def test_encoding(line, word):
    assert one(line) == word


def test_jmp_encodings_and_address_bit5():
    a = assemble("top: nop\njmp top\njmp x-- top [6]\njmp !y top\njmp tmo top\n")
    assert a.ok
    assert a.words[1:5] == [0x0000, 0x0640, 0x0060, 0x00E0]


def test_jmp_to_upper_half_sets_ext_bit():
    a = assemble(".origin 40\ntarget: nop\njmp target\n")
    assert a.ok
    assert a.words[41] == (1 << 16) | (40 & 0x1F)


def test_side_set_packs_top_bits_of_delay_field():
    # .side_set 1: delay has 4 bits, side value is bit 12
    assert one("out pins, 1 side 0 [1]", side_set=1) == 0x6101
    assert one("in pins, 1 side 1 [1]", side_set=1) == 0x5101
    # .side_set 2: delay has 3 bits, side value in bits 12:11
    assert one("nop side 3 [7]", side_set=2) == 0xA042 | (0b11111 << 8)


# ---- the sample programs from the ISA document ---------------------------------
@pytest.mark.parametrize("name,words", [
    ("uart_tx", 6), ("uart_rx", 10), ("spi_mode0", 2), ("spi_mode3", 5), ("i2c", 37),
    ("jtag", 8), ("can_tx", 36), ("can_rx", 5), ("can_rx_lc", 64),
])
def test_isa_examples_assemble_with_documented_sizes(name, words):
    a = assemble((EX / f"{name}.pasm").read_text(), name)
    assert a.ok, [d.format() for d in a.diagnostics]
    assert a.n_used == words


# i2c is command driven: the host's TX word carries the routine address in its top
# 6 bits ('out pc, 6'), so every routine must be reachable at any origin, in every image.
@pytest.mark.parametrize("src,prefix", [
    ("i2c", ""), ("demo_i2c_spi_jtag", ""), ("demo_uart_spi_i2c", ""), ("demo_uart_spi_i2c_jtag", "i2c_"),
])
def test_i2c_routines_reachable_by_out_pc(src, prefix):
    a = assemble((EX / f"{src}.pasm").read_text())
    assert a.ok, [d.format() for d in a.diagnostics]
    p = [q for q in a.programs if q.name == "i2c"][0]
    for name in ("idle", "start", "restart", "busy", "write", "read", "stop"):
        assert 0 <= p.labels[prefix + name][0] < 64
    assert p.labels[prefix + "idle"][0] == p.base            # the SM starts there after reset / restart
    for d in ("idle", "busy"):                                # pull block, then out pc, 6
        w = a.words[p.labels[prefix + d][0] + 1]
        assert (w >> 13) & 7 == 0b011 and (w >> 5) & 7 == 0b101 and w & 0x1F == 6


@pytest.mark.parametrize("demo,used", [
    ("demo_uart_spi_i2c", 55), ("demo_uart_can", 57), ("demo_i2c_spi_jtag", 47),
    ("demo_uart_spi_i2c_jtag", 53), ("demo_uart_spi_jtag_can", 52),
])
def test_demo_images_fit_in_64_words(demo, used):
    a = assemble((EX / f"{demo}.pasm").read_text())
    assert a.ok, [d.format() for d in a.diagnostics]
    assert a.n_used == used and len(a.programs) <= 4      # the chip has 4 state machines


def test_all_programs_share_one_image():
    a = assemble((EX / "demo_uart_spi_i2c.pasm").read_text())
    assert [p.name for p in a.programs] == ["i2c", "uart_tx", "uart_rx", "spi_mode0"]
    assert a.programs[1].base == 37            # placed right after i2c
    # jump targets in later programs are absolute addresses
    uart_tx = a.programs[1]
    jmp = a.words[uart_tx.base + 4]
    assert jmp & 0x1F == (uart_tx.labels["bitloop"][0] & 0x1F)


def test_jtag_and_can_key_words():
    j = assemble((EX / "jtag.pasm").read_text())
    assert j.words[4] == 0x6102 and j.words[5] == 0x5101      # out pins,2 side 0 [1] / in pins,1 side 1 [1]
    c = assemble((EX / "can_tx.pasm").read_text())
    assert c.words[3:5] == [0xE061, 0xE066]                   # set lc,1 / set lc,6
    assert c.words[20] == 0xA0C7 and c.words[24] == 0xA0CB    # mov osr,crc / mov osr,~null
    assert c.words[34] >> 16 == 1                             # jmp to word 33 needs address bit 5
    r = assemble((EX / "can_rx.pasm").read_text())
    assert r.words[2] == 0x2E04                               # wait 0 pin 4 [14]


def test_wrap_defaults_and_directives():
    a = assemble(".program p\nnop\n.wrap_target\nnop\nnop\n.wrap\nnop\n")
    p = a.programs[0]
    assert (p.eff_wrap_bottom, p.eff_wrap_top) == (1, 2)
    b = assemble("nop\nnop\n")
    assert (b.programs[0].eff_wrap_bottom, b.programs[0].eff_wrap_top) == (0, 1)


# ---- output formats ------------------------------------------------------------
def test_bin_hex_json(tmp_path):
    a = assemble((EX / "uart_tx.pasm").read_text())
    b = a.to_bin()
    assert len(b) == 64 * 3
    assert b[:3] == bytes([0x00, 0x80, 0xA0])             # word 0 = 0x080A0
    assert len(a.to_bin(trim=True)) == 6 * 3
    hx = a.to_hex().split()
    assert len(hx) == 64 and hx[0] == "080A0" and hx[6] == "00000"
    j = json.loads(a.to_json())
    assert j["words"][:2] == [0x080A0, 0xE600] and j["programs"][0]["labels"] == {"bitloop": 3}


def test_cli_writes_files_and_fails_without_output_on_error(tmp_path, capsys):
    good = tmp_path / "g.pasm"
    good.write_text("nop\n")
    out = tmp_path / "g.bin"
    assert main([str(good), "-o", str(out)]) == 0 and out.stat().st_size == 192
    bad = tmp_path / "b.pasm"
    bad.write_text("bogus\n")
    out2 = tmp_path / "b.bin"
    assert main([str(bad), "-o", str(out2)]) == 1 and not out2.exists()


# ---- error messages --------------------------------------------------------------
def test_unknown_mnemonic_suggests():
    [e] = errors("mvo x, y\n")
    assert "unknown instruction 'mvo'" in e.message and "mov" in e.hint


def test_bad_operand_suggests_and_points_at_it():
    [e] = errors("    out pin, 1\n")
    assert "unknown 'out' destination 'pin'" in e.message
    assert "did you mean 'pins'" in e.hint
    assert (e.line, e.col, e.length) == (1, 9, 3)


def test_range_errors():
    assert "out of range (0-31)" in errors("set x, 32\n")[0].message
    assert "out of range (1-16)" in errors("in pins, 0\n")[0].message
    assert "out of range (1-16)" in errors("out pins, 17\n")[0].message
    assert "pin index 19" in errors("wait 1 pin 19\n")[0].message
    assert "flag index 4" in errors("flag set 4\n")[0].message


def test_missing_and_extra_operands():
    assert "missing" in errors("set x\n")[0].message
    assert "unexpected '9'" in errors("set x, 1, 9\n")[0].message


def test_undefined_and_duplicate_labels():
    [e] = errors("jmp nowhere\n")
    assert "undefined label 'nowhere'" in e.message
    [e] = errors("a: nop\na: nop\n")
    assert "already defined on line 1" in e.message
    assert "did you mean 'bitloop'" in errors("bitloop: nop\njmp bitlop\n")[0].hint


def test_jmp_condition_typo_gets_a_hint():
    [e] = errors("l: nop\njmp x- l\n")
    assert "x--" in (e.hint or "") and "condition" in e.message


def test_reserved_word_label():
    assert "reserved" in errors("pins: nop\n")[0].message


def test_side_set_errors():
    [e] = errors("nop side 1\n")
    assert "no side-set pins" in e.message
    [e] = errors(".side_set 1\nnop\n")
    assert "missing 'side' value" in e.message
    [e] = errors(".side_set 1\nnop side 2\n")
    assert "does not fit" in e.message
    [e] = errors(".side_set 1\nnop side 0 [16]\n")
    assert "delay 16 out of range (0-15)" in e.message
    [e] = errors("nop [32]\n")
    assert "delay 32 out of range (0-31)" in e.message
    assert "must come before" in errors("nop\n.side_set 1\n")[0].message


def test_all_errors_reported_and_addresses_stay_correct():
    src = "a: nop\nbogus\nb: nop\nset x, 99\njmp b\n"
    a = assemble(src)
    assert [d.line for d in a.diagnostics] == [2, 4]
    assert a.programs[0].labels["b"][0] == 2          # bad line still occupies one word
    assert not a.ok


def test_memory_overflow_reported_once():
    errs = errors("nop\n" * 70)
    assert len(errs) == 1 and "program memory full" in errs[0].message
    assert "word 64" in errs[0].message


def test_overlap_and_origin_rules():
    src = ".program a\nnop\nnop\n.program b\n.origin 1\nnop\n"
    assert "overlaps 'a'" in errors(src)[0].message
    assert ".origin must" in errors("nop\n.origin 4\n")[0].message


def test_wrap_errors():
    assert ".wrap needs" in errors(".wrap\n")[0].message
    assert "no instruction after" in errors("nop\n.wrap_target\n")[0].message


def test_unknown_directive_and_define():
    assert "did you mean '.side_set'" in errors(".sideset 1\n")[0].hint
    a = assemble(".define N 7\nset x, N\nset y, N-1\n")
    assert a.ok and a.words[:2] == [0xE027, 0xE046]


def test_error_format_has_source_line_and_caret():
    d = errors("    set x, 99\n")[0]
    text = d.format()
    assert "<input>:1:12: error:" in text and "^^" in text and "set x, 99" in text
