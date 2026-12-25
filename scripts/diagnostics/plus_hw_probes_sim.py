#!/usr/bin/env python3
"""Run every plus_hw_probes screen on the production simulation model.

Builds the D5 production-T80 fixture (sim/plus prepare_d5_boot.py, GHDL T80 netlist)
with diagnostic probe ports, then runs one cartridge per start screen and writes
<out>/<NN>.ppm plus <NN>-events.txt. Diagnostic only: outputs are simulation
predictions to compare with original-hardware photographs, never expectations.
"""
import argparse
import os
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
PORTS = {
    'g_hcc': (8, 'mb.asic_vid.HCC'),
    'g_vc': (7, 'mb.plus_vc'),
    'g_rc': (5, 'mb.plus_rc'),
    'g_fire': (1, 'mb.asic_ga.raster_fire'),
    'g_int_n': (1, 'mb.INT_n'),
    'g_adj': (1, 'mb.asic_vid.ADJ'),
    'g_split': (1, 'mb.asic_vid.crtc.split_latch_event'),
    'g_store': (14, 'mb.asic_vid.crtc.vma_latch'),
    'g_ssa': (14, 'mb.asic_vid.SSA'),
    'g_splt': (8, 'mb.asic_vid.SPLT'),
    # PA7 follow-up: passive cause-chain taps (diagnostic fixture only).
    # g_c52/g_intcnt/g_classicn/g_progn read asic_ga_timing internals
    # (intcnt52 pulse, 6-bit scanline counter, classic/programmed latches).
    # g_intcycle reads the GHDL-T80 netlist wire mb.CPU.intcycle_n
    # (T80pa.vhd:96, already proven by d5_ack_sample in prepare_d5_boot.py);
    # g_insn reads the motherboard cpu_insn_start observation port.
    'g_intcnt': (6, 'mb.asic_ga.intcnt_reg'),
    'g_c52': (1, 'mb.asic_ga.intcnt52'),
    'g_classicn': (1, 'mb.asic_ga.classic_int_n'),
    'g_progn': (1, 'mb.asic_ga.programmed_int_n'),
    'g_intcycle': (1, 'mb.CPU.intcycle_n'),
    'g_insn': (1, 'mb.cpu_insn_start'),
    # Companion PA7 overlap: observe full ACK clear interval and attribution.
    'g_ack': (1, 'mb.asic_ga.intack'),
    'g_clear': (1, 'mb.asic_ga.int_ack_active'),
    'g_delivery': (1, 'mb.asic_ga.classic_int_n'),
    'g_m1n': (1, 'mb.M1_n'),
    'g_vector': (8, 'mb.plus_vec_byte'),
    'g_dcsr': (8, 'mb.asic_page.dcsr'),
    'g_dma_set': (3, 'mb.dma_int_set'),
    'g_dma_stop': (3, 'mb.dma_dcsr_ena_clr'),
    # PA8/PA10 contention control: DMA fetch slots and channel enables.
    'g_dmast': (5, 'mb.dma_sound.state'),
    'g_dmaena': (3, 'mb.dma_dcsr_ena'),
    'g_fetch_open': (3, 'mb.dma_sound.fetch_open'),
}


# present=True adds the production presentation delay and colour converter
# (as wired in Amstrad.sv, Full profile, colour mix, native pixel enable)
# and writes <prefix>-present.txt for the last complete frame.
PRESENT_TOP = """
wire [11:0] g_present_view_rgb;
wire [1:0] g_present_view_mode;
wire g_present_view_plus, g_present_view_raw, g_present_view_native, g_present_view_tag;
wire g_present_view_hs, g_present_view_vs, g_present_view_hbl, g_present_view_vbl;
amstrad_video_presentation g_present_delay (
    .clk(clk), .rgb_in({mb.red, mb.green, mb.blue}),
    .full_phase_vblank(mb.full_phase_vblank),
    .full_phase_rgb(mb.full_phase_rgb), .full_phase_valid(mb.full_phase_valid),
    .plus_in(plus_mode), .mode_in(mb.mode), .raw_crt_in(mb.raw_crt),
    .native_cadence_in(mb.native_cadence), .pixel_vblank_in(mb.pixel_vblank),
    .field_in(1'b0), .frame_field_in(1'b0), .progress_in(1'b0),
    .hs_in(mb.hsync), .vs_in(mb.vsync), .hblank_in(mb.hblank), .vblank_in(mb.vblank),
    .rgb_out(g_present_view_rgb), .plus_out(g_present_view_plus), .mode_out(g_present_view_mode),
    .raw_crt_out(g_present_view_raw), .native_cadence_out(g_present_view_native),
    .pixel_vblank_out(g_present_view_tag), .field_out(), .frame_field_out(), .progress_out(),
    .hs_out(g_present_view_hs), .vs_out(g_present_view_vs),
    .hblank_out(g_present_view_hbl), .vblank_out(g_present_view_vbl)
);
amstrad_video_color g_present_color (
    .CLK_VIDEO(clk), .ce_16(ce_16), .hq2x(1'b0), .pixel_vblank(g_present_view_tag),
    .pixel_rate_select(1'b0), .plus_mode(g_present_view_plus), .mode(g_present_view_mode),
    .mix(3'd0), .r4(g_present_view_rgb[11:8]), .g4(g_present_view_rgb[7:4]), .b4(g_present_view_rgb[3:0]),
    .hs(g_present_view_hs), .vs(g_present_view_vs), .hbl(g_present_view_hbl), .vbl(g_present_view_vbl),
    .ce_pix(g_present_ce), .R_out(g_present_rgb[23:16]), .G_out(g_present_rgb[15:8]), .B_out(g_present_rgb[7:0]),
    .HSync(), .VSync(), .HBlank(), .VBlank()
);
"""
PRESENT_RTL = ('rtl/amstrad_video_presentation.v', 'rtl/amstrad_video_color.sv', 'rtl/color_mix.sv')


def build_model(obj, cxx, rtl_overrides=None, present=False):
    subprocess.run(['make', '-C', str(ROOT / 'sim/plus'), 'd5-prepare'], check=True)
    top = ROOT / 'sim/plus/obj_dir/d5_sources/p10_boot_test_top.v'
    s = top.read_text()
    anchor = 'output      [1:0] dbg_video_gamode,'
    assert s.count(anchor) == 1, 'fixture port list changed'
    s = s.replace(anchor, anchor + '\n' + '\n'.join(f'output [{w - 1}:0] {n},' for n, (w, _) in PORTS.items()))
    s = s.replace('endmodule', '\n'.join(f'assign {n} = {e};' for n, (_, e) in PORTS.items()) + '\nendmodule', 1)
    # --contend drives the otherwise idle SDRAM tape-read client (priority
    # above video/DMA reads); zero by default, so ordinary runs are unchanged.
    assert s.count(".tape_rd(1'b0),") == 1, 'fixture tape port changed'
    s = s.replace(".tape_rd(1'b0),", '.tape_rd(g_tape_rd),').replace(anchor, anchor + '\ninput g_tape_rd,', 1)
    if present:
        s = s.replace(anchor, anchor + '\noutput g_present_ce,\noutput [23:0] g_present_rgb,', 1)
        s = s.replace('endmodule', PRESENT_TOP + 'endmodule', 1)
    probe_top = obj / 'p10_boot_test_top.v'
    obj.mkdir(parents=True, exist_ok=True)
    probe_top.write_text(s)
    # Reuse the Makefile's D5 source list rather than duplicating it.
    rtl = subprocess.run(['make', '-s', '-f', '-', 'print-d5'], cwd=ROOT / 'sim/plus',
                         input='include Makefile\nprint-d5:\n\t@echo $(D5_RTL)\n',
                         check=True, capture_output=True, text=True).stdout.split()
    for source, replacement in (rtl_overrides or {}).items():
        assert rtl.count(str(source)) == 1, f'override source missing: {source}'
        rtl[rtl.index(str(source))] = str(replacement)
    if present:
        rtl += [str(ROOT / p) for p in PRESENT_RTL]
    cflags = f'-std=c++17 -O2 -I{ROOT / "sim/plus"}' + (' -DPLUS_HW_PRESENT' if present else '')
    cmd = ['verilator', '--cc', '--exe', '--build', '-j', '8', '+1364-2001ext+.v', '+1800-2017ext+.sv',
           '-UVERILATOR', '-DP10_DMA_MOBO_REAL_IO', '--top-module', 'p10_boot_test_top', '-GSYNC_FILTER=0',
           '--Mdir', str(obj), '-Wno-fatal', '-Wno-PROCASSWIRE', '-CFLAGS', cflags,
           '-o', 'plus_hw_probes_sim', str(probe_top), *rtl, str(HERE / 'plus_hw_probes_sim.cpp')]
    env = dict(os.environ, MAKEFLAGS=f'CXX={cxx}') if cxx else None
    subprocess.run(cmd, check=True, env=env, stdout=subprocess.DEVNULL)
    return obj / 'plus_hw_probes_sim'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/plus-hw-probes/sim')
    parser.add_argument('--frames', type=int, default=30)
    parser.add_argument('--screens', type=int, nargs='*')
    parser.add_argument('--cxx', default='/opt/homebrew/opt/llvm/bin/clang++')
    parser.add_argument('--no-build', action='store_true')
    args = parser.parse_args()
    obj = ROOT / 'sim/plus/obj_dir/plus_hw_probes_sim'
    binary = obj / 'plus_hw_probes_sim' if args.no_build else build_model(obj, args.cxx)
    import plus_hw_probes
    screens = args.screens if args.screens else range(1, len(plus_hw_probes.TESTS))
    if any(n < 0 or n >= len(plus_hw_probes.TESTS) for n in screens):
        parser.error('screen number out of range')
    args.out.mkdir(parents=True, exist_ok=True)
    for n in screens:
        plus_hw_probes.build(args.out, n)

    def run(n):
        cpr = args.out / f'plus-hw-probes-start{n:02d}.cpr'
        r = subprocess.run([str(binary), str(cpr), str(args.out / f'{n:02d}'), str(args.frames)],
                           capture_output=True, text=True)
        return n, r.returncode, (r.stdout + r.stderr).strip()

    failed = []
    with ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as pool:
        for n, code, text in pool.map(run, screens):
            print(f'{n:02d}: exit {code} {text}')
            if code:
                failed.append(n)
    if failed:
        raise SystemExit(f'probe simulation failed for screens: {failed}')


if __name__ == '__main__':
    import sys
    sys.path.insert(0, str(HERE))
    main()
