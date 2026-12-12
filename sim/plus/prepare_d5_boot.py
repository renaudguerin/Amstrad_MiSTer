"""Adapt the P10 fixture to the generated production T80 and top-level /EXP.
Generated files stay in obj_dir; production RTL and CPRs are never modified.
"""
from pathlib import Path
import re
root = Path(__file__).resolve().parents[2]
out = root / 'sim/plus/obj_dir/d5_sources'
out.mkdir(parents=True, exist_ok=True)
s = (root / 'sim/plus/p10_boot_test_top.v').read_text()
s = s.replace('input             clk,', 'input d5_tape_in,\n\toutput d5_tape_out,\n\toutput d5_tape_motor,\n\tinput [10:0] d5_key,\n\toutput [7:0] d5_romsel,\n\toutput [7:0] d5_a,\n\toutput d5_ack_sample,\n\tinput             clk,', 1)
s = s.replace('input d5_tape_in,', 'input d5_fast,\n\tinput d5_tape_in,', 1)
s = s.replace(".ps2_key(11'd0)", '.ps2_key(d5_key)').replace(".no_wait(1'b1)", ".no_wait(d5_fast)")
s = s.replace(".tape_in(1'b0)", '.tape_in(d5_tape_in)').replace('.tape_out()', '.tape_out(d5_tape_out)').replace('.tape_motor()', '.tape_motor(d5_tape_motor)')
if s.count(".no_wait(d5_fast)") != 1:
    raise SystemExit('P10 no_wait fixture wiring changed; update adapter')
s = s.replace('mb.CPU.cen_n', 'mb.CPU.CEN_n').replace('mb.CPU.cen_p;', 'mb.CPU.CEN_p;').replace('mb.CPU.wait_n', 'mb.CPU.WAIT_n')
s = s.replace('mb.CPU.u0.tstate', 'mb.CPU.tstate').replace('mb.CPU.u0.mc_max', 'mb.CPU.u0.mcycles')
s = s.replace('endmodule', 'assign d5_v_hcc = mb.asic_vid.hcc;\nassign d5_v_charline = mb.asic_vid.charline;\nassign d5_v_raster = mb.asic_vid.raster;\nassign d5_v_raeff = mb.asic_vid.ra_eff;\nassign d5_v_vma = mb.asic_vid.vma;\nassign d5_v_vmal = mb.asic_vid.vma_latch;\nassign d5_v_clken = mb.asic_vid.CLKEN;\nassign d5_v_hcc_last = mb.asic_vid.hcc_last;\nassign d5_v_r1 = mb.asic_vid.R1_h_displayed;\nassign d5_v_split_ev = mb.asic_vid.split_latch_event;\nassign d5_v_row_ev = mb.asic_vid.row_latch_event;\nassign d5_v_splt = mb.asic_vid.SPLT;\nassign d5_v_ssa = mb.asic_vid.SSA;\nassign d5_v_sscr = mb.asic_vid.SSCR;\nassign d5_a_intack = mb.asic_page.intack;\nassign d5_a_intack_m1 = mb.asic_page.intack_m1;\nassign d5_a_vec = mb.asic_page.vec_byte;\nassign d5_a_src = mb.asic_page.ack_src;\nassign d5_a_seen = mb.asic_page.ack_seen;\nassign d5_a_flags = mb.asic_page.dcsr_flags;\nassign d5_a_int = mb.asic_page.int_pending;\nassign d5_a_dcsr = mb.asic_page.dcsr;\nassign d5_w_cs = (mb.asic_page.eff_cs & ~mb.asic_page.sna_wr);\nassign d5_w_addr = mb.asic_page.eff_addr;\nassign d5_w_data = mb.asic_page.eff_data;\nassign d5_s_tick = (mb.CPU.CEN_n && mb.CPU.cen_pol);\nassign d5_s_stall = (mb.CPU.CEN_n && mb.CPU.cen_pol && mb.CPU.tstate == 3\'b010 && !mb.CPU.WAIT_n);\nassign d5_s_rdy = (!(mb.ready | (mb.IORQ_n & mb.MREQ_n) | mb.fast_ready));\nassign d5_s_cart = mb.plus_mem_wait;\nassign d5_s_ppi = mb.dma_ppi_wait;\nassign d5_s_dmaown = mb.dma_load_owner;\nassign d5_s_sprq = mb.plus_spr_fq_req;\nendmodule', 1)
s = s.replace('endmodule', 'assign d5_romsel = mmu.romsel;\nassign d5_a = mb.CPU.REG[7:0];\nendmodule', 1)
# T80.vhd consumes DInst as the IM2 vector at the enabled M1/T2 edge.
s = s.replace('endmodule', "assign d5_ack_sample = mb.CPU.CEN_p && !mb.CPU.cen_pol && (mb.CPU.tstate == 3'b010) && (mb.CPU.mcycle == 3'b001) && !mb.CPU.intcycle_n;\nendmodule", 1)
# Compile the actual production assignment, so reverting Amstrad.sv is tested.
config = re.search(r"^wire plus_exp_n = (.*);$", (root / 'Amstrad.sv').read_text(), re.M)
if not config:
    raise SystemExit('Cannot locate production plus_exp_n assignment')
if s.count("wire plus_exp_n  = 1'b1;") != 1:
    raise SystemExit('P10 /EXP fixture assignment changed; update adapter')
s = s.replace("wire plus_exp_n  = 1'b1;", 'wire plus_exp_n = ' + config[1].replace('plus_model', 'plus_model_i') + ';')
# PA6b compiles the real top-level SDRAM gates, as /EXP above. Unsupported
# classic expansion and reset-loader inputs are tied inactive in this fixture.
production = (root / 'Amstrad.sv').read_text().split('sdram sdram', 1)[1]
for port in ('oe', 'we'):
    expr = re.search(r'\.' + port + r'\s*\(([^\n]+)\),', production)
    if not expr:
        raise SystemExit('Cannot locate production SDRAM ' + port)
    gate = re.sub(r'\breset\b', 'sys_reset', expr[1])
    s, count = re.subn(r'\.' + port + r'\(sys_reset \?[^\n]+\),',
                       '.' + port + '(' + gate + '),', s)
    if count != 1:
        raise SystemExit('P10 SDRAM gate changed: ' + port)
s = s.replace('wire plus_aspage_sel =',
              "wire mf2_ram_en = 1'b0, mf2_rom_en = 1'b0, boot_wr = 1'b0;\n\twire plus_aspage_sel =")
# Production SNA loader. The chunk walker, header decoders, apply sequencer,
# CPC+ parser and classic_crtc_select admission are sliced out of Amstrad.sv
# verbatim, so the capture tool executes the shipped loader rather than a C++
# copy. Only the surrounding names (clock, SDRAM mux, cartridge/ROM-loader
# terms) are fixture glue. The capture CLI's --sna drives d5_sna_dl and the
# shared ioctl_* bus the way hps_io does for index 6.
amstrad = (root / 'Amstrad.sv').read_text()

def between(text, start, end):
    a = text.index(start)
    return text[a:text.index(end, a)]

def instance(text, head):
    a = text.index(head)
    return text[a:text.index('\n);', a) + 3]

sna_decl = between(amstrad, 'wire [24:0] sna_mem_addr', 'wire        rom_lookup;')
ioctl_wait_expr = re.search(r'^assign ioctl_wait = (.*);$', sna_decl, re.M)
if not ioctl_wait_expr:
    raise SystemExit('Cannot locate production ioctl_wait assignment')
sna_decl = sna_decl.replace(ioctl_wait_expr[0], '')
walker = between(amstrad, 'reg         romdl_wait = 0;', '\told_cart_download <= cart_download;') + 'end\n'
apply_inst = instance(amstrad, 'sna_apply sna_apply')
parser_inst = instance(amstrad, 'plus_sna_parser plus_sna_parser')
select_inst = instance(amstrad, 'classic_crtc_select classic_crtc_selector')
cart_hold = re.search(r'^wire cart_reset_hold = ([^;]+);$', amstrad, re.M)
parser_reset = re.search(r'^wire sna_parser_reset = ((?:.|\n)*?);$', amstrad, re.M)
asic_reset = re.search(r'^wire plus_asic_reset = (.*);$', amstrad, re.M)
if not cart_hold or not parser_reset or not asic_reset:
    raise SystemExit('Cannot locate production SNA reset terms')
# Map the production cartridge-load terms onto the fixture's CPR sequencer.
fixture_names = {'reset_apply': 'reset_btn', 'rom_download': "1'b0", 'dan_download': "1'b0",
                 'cart_download': 'cpr_download', 'cart_finish_pending': 'cpr_finish_pending',
                 'old_cart_download_reset': 'old_cpr_download_reset', 'cart_apply_cnt': 'cpr_apply_cnt'}
def fixture_expr(expr):
    for k, v in fixture_names.items():
        expr = re.sub(r'\b' + k + r'\b', v, expr)
    return expr
glue = """
	// ---- Production SNA loader (sliced from Amstrad.sv by prepare_d5_boot.py) ----
	wire clk_sys = clk;
	wire ce_ref = clkref_int;
	wire sna_download_request = d5_sna_dl;
	wire sna_download;
	wire sna_unavailable;
	wire [1:0] classic_crtc_type;
	wire [1:0] classic_crtc_applied;
	wire reset_apply = reset_btn;
	wire [63:0] status = 64'd0;
	wire rom_download = 1'b0, dan_write_accepted = 1'b0;
	wire rom_route_valid = 1'b0, rom_route_promote = 1'b0;
	wire [1:0] rom_route_initial_bank = 2'd0;
	wire [8:0] rom_route_dest_a_hi = 9'd0;
	wire [13:0] rom_route_dest_a_lo = 14'd0;
	wire cart_ioctl_wait = 1'b0, tape_queue_wait = 1'b0;
	wire ioctl_download = sna_download_request;
""" + select_inst + sna_decl + walker + apply_inst + """
	wire cart_reset_hold = """ + fixture_expr(cart_hold[1]) + """;
	wire sna_parser_reset = """ + fixture_expr(parser_reset[1]) + """;
	assign applied_model = 2'd0;
	assign applied_distributor = 3'd0;
	always @(posedge clk) old_sna_download_reset <= sna_download;
	wire plus_asic_reset_sna = """ + fixture_expr(asic_reset[1]) + """;
	// Disabled (default), the ASIC reset stays the legacy sys_reset so the
	// P10/D5 regression modes are cycle-identical to before.
	wire plus_asic_reset = d5_sna_en ? plus_asic_reset_sna : sys_reset;
""" + parser_inst + """
	assign d5_sna_hold = sna_hold;
	assign d5_sna_apply_cnt = sna_apply_cnt;
	assign d5_sna_cpc_plus_start = sna_cpc_plus_start;
	assign d5_sna_active = plus_sna_active;
	assign d5_sna_load = sna_load;
	assign d5_sna_model = sna_model;
	// ---- end production SNA loader ----
	// Production ioctl_wait: CPR parser OR the SNA walker/parser terms.
	assign ioctl_wait = cpr_ioctl_wait | (""" + ioctl_wait_expr[1] + """);

"""
if s.count('\tassign ioctl_wait = cpr_ioctl_wait;\n') != 1:
    raise SystemExit('P10 ioctl_wait wiring changed; update adapter')
s = s.replace('\tassign ioctl_wait = cpr_ioctl_wait;\n', '')
anchor = '\t// Reset sequencing matching Amstrad.sv'
if s.count(anchor) != 1:
    raise SystemExit('P10 reset anchor changed; update adapter')
s = s.replace(anchor, glue + anchor)
s = s.replace('input d5_tape_in,', 'input d5_sna_dl,\n\toutput [7:0] d5_v_hcc,\n\toutput [6:0] d5_v_charline,\n\toutput [4:0] d5_v_raster,\n\toutput [4:0] d5_v_raeff,\n\toutput [13:0] d5_v_vma,\n\toutput [13:0] d5_v_vmal,\n\toutput d5_v_clken,\n\toutput d5_v_hcc_last,\n\toutput [7:0] d5_v_r1,\n\toutput d5_v_split_ev,\n\toutput d5_v_row_ev,\n\toutput [7:0] d5_v_splt,\n\toutput [13:0] d5_v_ssa,\n\toutput [7:0] d5_v_sscr,\n\toutput d5_a_intack,\n\toutput d5_a_intack_m1,\n\toutput [7:0] d5_a_vec,\n\toutput [2:0] d5_a_src,\n\toutput d5_a_seen,\n\toutput [2:0] d5_a_flags,\n\toutput d5_a_int,\n\toutput [7:0] d5_a_dcsr,\n\toutput d5_w_cs,\n\toutput [13:0] d5_w_addr,\n\toutput [7:0] d5_w_data,\n\toutput d5_s_tick,\n\toutput d5_s_stall,\n\toutput d5_s_rdy,\n\toutput d5_s_cart,\n\toutput d5_s_ppi,\n\toutput d5_s_dmaown,\n\toutput d5_s_sprq,\n\tinput d5_sna_en,\n\toutput d5_sna_hold,\n\toutput [2:0] d5_sna_apply_cnt,\n\toutput d5_sna_cpc_plus_start,\n\toutput d5_sna_active,\n\toutput d5_sna_load,\n\toutput [1:0] d5_sna_model,\n\tinput d5_tape_in,', 1)
old = 'sys_reset <= reset_base | cpr_download |'
if s.count(old) != 1:
    raise SystemExit('P10 sys_reset changed; update adapter')
s = s.replace(old, 'sys_reset <= reset_base | sna_owner_reset_hold | cpr_download |')
# SDRAM boot-write mux, as Amstrad.sv: reset ? boot_* : CPU.
for old, new in ((".addr(ram_a),", ".addr(sys_reset ? boot_a : ram_a),"),
                 (".bank(mem_bank),", ".bank(sys_reset ? boot_bank : mem_bank),"),
                 (".din(cpu_dout),\n\t\t.dout(ram_dout)", ".din(sys_reset ? boot_dout : cpu_dout),\n\t\t.dout(ram_dout)")):
    if s.count(old) != 1:
        raise SystemExit('P10 SDRAM wiring changed: ' + old)
    s = s.replace(old, new)
s = s.replace("wire mf2_ram_en = 1'b0, mf2_rom_en = 1'b0, boot_wr = 1'b0;", "wire mf2_ram_en = 1'b0, mf2_rom_en = 1'b0;")
s = s.replace('.ready(),', '.ready(sdram_ready),')
# MMU and motherboard SNA inputs come from the production loader.
mmu = re.search(r"\t\t\.sna_load\(1'b0\),\n\t\t\.sna_rmr2\(8'd0\),(?:.|\n)*?\.sna_seq_state\(5'd0\)", s)
prod_mmu = re.search(r"\t\.sna_load\(sna_start\),\n\t\.sna_rmr2\(plus_sna_rmr2\),(?:.|\n)*?\.sna_seq_state\(plus_sna_seq_state\)", amstrad)
if not mmu or not prod_mmu:
    raise SystemExit('Cannot locate MMU SNA port blocks')
s = s.replace(mmu[0], '\t\t' + prod_mmu[0].strip())
mb = re.search(r"\t\t\.sna_load_armed\(1'b0\),\n\t\t\.sna_cpu_dir(?:.|\n)*?\.plus_asic_reset\(sys_reset\),", s)
prod_mb = re.search(r"\t\.sna_start\(sna_start\),\n\t\.sna_load_armed\(sna_load_armed\),\n\t\.sna_v3\(sna_v3\),\n\t\.sna_cpu_dir(?:.|\n)*?\.plus_asic_reset\(plus_asic_reset\),", amstrad)
if not mb or not prod_mb:
    raise SystemExit('Cannot locate motherboard SNA port blocks')
# The P10 top already ties off the snapshot-save ports; the harness never saves.
prod_mb_ports = re.sub(r"\t\.snap_\w+\([^)]*\),\n", "", prod_mb[0])
s = s.replace(mb[0], '\t\t' + prod_mb_ports.strip())
(out / 'p10_boot_test_top.v').write_text(s)
s = (root / 'rtl/Amstrad_motherboard.v').read_text()
a = s.index('T80pa CPU'); b = s.index('\n);', a); part = s[a:b]
ports = re.findall(r'\binput\s+(?:\[[^]]+\]\s*)?(\w+)', (root/'sim/obj_dir/t80/T80pa.v').read_text().split('module T80pa')[1].split(');')[0])
ports += ['A','DO','RD_n','WR_n','IORQ_n','MREQ_n','M1_n','RFSH_n','HALT_n']
for p in ports:
    part = re.sub(r'\.'+re.escape(p.lower())+r'\(', '.'+p+'(', part)
part += ",\n.OUT0(1'b0), .R800_mode(1'b0)"
(out / 'Amstrad_motherboard.v').write_text(s[:a]+part+s[b:])
