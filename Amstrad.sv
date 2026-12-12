//============================================================================
//  Amstrad CPC 6128
//  Copyright (C) 2018-2019 Sorgelig
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
assign DDRAM_RD = 0;   // the SSM event ring and the SNA save write only; see below

assign LED_USER  = mf2_en | ioctl_download | tape_led | tape_adc_act;
assign LED_DISK  = 0;
assign LED_POWER = 0;
assign BUTTONS   = 0;
assign VGA_SCALER= 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

// Status Bit Map:
// 0         1         2         3          4         5         6
// 01234567890123456789012345678901 23456789012345678901234567890123
// 0123456789ABCDEFGHIJKLMNOPQRSTUV 0123456789ABCDEFGHIJKLMNOPQRSTUV
// XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX XXXXXXXXXXXXXXXXXXXXXXXXXXX  XX

`include "build_id.v"
// Explicit private build profile; disabled builds keep the three-choice OSD
// and reserved mode3=Full behavior byte-for-byte.
`ifdef V1_CRT_RESPONSE_PRIVATE
localparam ENABLE_CRT_RESPONSE = 1;
`else
localparam ENABLE_CRT_RESPONSE = 0;
`endif
localparam CONF_STR = {
	"Amstrad;;",
	// status_menumask bits: rtl/plus/plus_menu_capability_mask.v. H<n> hides
	// an entry while bit n is set, h<n> while it is clear; hidden entries take
	// no row. Hardware options apply only at reset (hardware_apply_pending).
	"h4S0,DSK,Mount A:;",
	"h4S1,DSK,Mount B:;",
	"h5F4,CDT,Load tape;",
	"F8,CPRCRO,Load cart/ROM set;",
	"F6,SNA,Load snapshot;",
	"-;",
	"P1,Hardware;",
	"P2,Expansions;",
	"P3,Audio & Video;",
	"P4,Input;",
	"hAP5,ROMs;",
	"P6,Developer;",

	"P1-;",
	"P1O[34:33],Plus model,Off,GX4000,6128+,464+;",
	"hCP1O[5:4],Model,CPC 6128,CPC 664,CPC 464;",
	"hCP1O[40:39],Firmware language,English,French,Spanish,Danish;",
	"hCP1O[3:2],CRTC,Type 1,Type 0,Type 2 (experimental),Type 4 (experimental);",
	"H8P1oAC,Distributor,Amstrad,Orion,Schneider,Awa,Solavox,Saisho,Triumph,Isp;",
	"h7P1R0,Reset & apply changes;",
	"P1-;",
	"h4P1OGH,FDC,Original,Fast,Disabled;",
	"P1O6,CPU timings,Original,Fast;",

	"P2-;",
	"P2OO,Playcity,Disabled,Enabled;",
	"P2OEF,Multiface 2,Disabled,Enabled,Hidden;",
	"P2OJ,Mouse (Kempston/SF2/MP),On,Off;",
	"P2OL,AMX Mouse,Disabled,Joystick 1;",
	"P2-;",
	"h3P2F5,ROM,Load Dandanator ROM;",
	"h9P2R[32],Reset & detach Dandanator;",

	"P3-;",
	"P3OPQ,Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"P3OST,Scale,Normal,V-Integer,Narrower HV-Integer,Wider HV-Integer;",
	"P3O[50:49],Border,Full,Narrow,None;",
	"h1P3OR,Vertical crop,No,Yes;",
	"P3O9A,Scandoubler Fx,None,HQ2x,CRT 25%,CRT 50%;",
	"P3OU,Pixel clock,16MHz,Adaptive;",
	"H2P3OBD,Display,Color (GA),Color (ASIC),Green (GT-65),Amber,Cyan,White;",
	"H3P3O[58:56],Display,Color,Green,Amber,Cyan,White (MM-12);",
	"P3OV,Tape progressbar,Off,On;",
	"P3-;",
	"P3O78,Stereo mix,none,25%,50%,100%;",
	"h5P3OK,Tape sound,Disabled,Enabled;",

	"P4-;",
	"P4OI,Joysticks swap,No,Yes;",
	"P4O[62:61],SNAC,Off,Player 1,Player 2;",
	"P4OM,Right Shift,Backslash,Shift;",
	"P4ON,Keypad,Numbers,Symbols;",

	"h3P5-;",
	"h3P5O[55:51],ROM slot,Lower OS,Upper 0,Upper 1,Upper 2,Upper 3,Upper 4,Upper 5,Upper 6,Upper 7,Upper 8,Upper 9,Upper 10,Upper 11,Upper 12,Upper 13,Upper 14,Upper 15;",
	"h3P5F9,ROME??,Load into slot;",
	"hBP5-;",
	"hBP5O[48:45],Upper ROM slot,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15;",
	"hBP5F7,ROME??,Load upper ROM;",
	"hBP5R[41],Clear Plus ROMs and reset;",

	"P6-;",
`ifdef V1_CRT_RESPONSE_PRIVATE
	"P6O[36:35],Video output,Full,Raw pixels,Raw CRT,CRT response;",
`else
	"P6O[36:35],Sync filter,Full,Raw pixels,Raw CRT;",
`endif
	"P6O[37],SSM markers,Off,On;",
	"P6T[38],Save snapshot;",

	"-;",
	"R0,Reset;",
	"J,Fire 1,Fire 2,Fire 3;",
	"I,Snapshot saved,Snapshot refused,Snapshot cancelled,Cartridge refused,Cartridge loaded (ROMs skipped),ROM set loaded (ROMs skipped),ROM set needs classic CPC,Plus needs a cartridge,Plus ROM refused;",
	"V,v",`BUILD_ID
};

//////////////////////////////////////////////////////////////////////////

wire clk_sys;
wire locked;
wire [15:0] status_menumask;
wire st_right_shift_mod = status[22];
wire st_keypad_mod = status[23];
wire st_progressbar = status[31];

pll pll
(
	.refclk(CLK_50M),
	.outclk_0(clk_sys),
	.locked(locked)
);

// Remember a loss of PLL lock even if clk_sys stops. Only the first
// register clears asynchronously. SDRAM samples init as a synchronous
// admission control, so synchronize both edges before distributing it.
reg lock_seen = 1'b0;
always @(posedge clk_sys or negedge locked) begin
	if (!locked) lock_seen <= 1'b0;
	else lock_seen <= 1'b1;
end

(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *) reg lock_meta = 1'b0;
(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *) reg lock_sys = 1'b0;
always @(posedge clk_sys) begin
	lock_meta <= lock_seen;
	lock_sys <= lock_meta;
end

reg ce_ref, ce_u765;
reg ce_16;
always @(posedge clk_sys) begin
	reg [2:0] div = 0;

	div     <= div + 1'd1;

	ce_ref  <= !div;
	ce_u765 <= !div[2:0]; //8 MHz
	ce_16   <= !div[1:0]; //16 MHz
end

//////////////////////////////////////////////////////////////////////////

wire [31:0] sd_lba;
wire  [1:0] sd_rd;
wire  [1:0] sd_wr;
wire  [1:0] sd_ack;
wire  [8:0] sd_buff_addr;
wire  [7:0] sd_buff_dout;
wire  [7:0] sd_buff_din;
wire        sd_buff_wr;
wire  [1:0] img_mounted;
wire [63:0] img_size;
wire        img_readonly;

wire        ioctl_wr;
wire [26:0] ioctl_addr;
wire  [7:0] ioctl_dout;
wire        ioctl_download;
wire [15:0] file_index;
wire  [7:0] ioctl_index = file_index[7:0];
wire [31:0] ioctl_file_ext;
wire        ioctl_wait;

// OSD info popup for the SNA save (index into the CONF_STR "I," entry),
// driven beside the save logic below the SSM marker.
reg         save_info_req = 1'b0;
reg   [7:0] save_info = 8'd0;

wire [10:0] ps2_key;
wire [24:0] ps2_mouse;

wire  [1:0] buttons;
wire  [6:0] joy1_usb;
wire  [6:0] joy2_usb;
wire [63:0] status;

wire        forced_scandoubler;
wire [21:0] gamma_bus;

wire  [1:0] snac_player = status[62:61];
wire [15:0] joydb_1;
wire [15:0] joydb_2;
wire        joydb_1ena;
wire        joydb_2ena;

// The DB9 contacts are independent active-low inputs. Leave the local
// player selection and OSD mask on the synchronized side.
(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *) reg [6:0] user_meta = '1;
(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *) reg [6:0] user_sys = '1;
always @(posedge clk_sys) begin
	user_meta <= USER_IN;
	user_sys <= user_meta;
end

joydb joydb
(
	.USER_IN(user_sys),
	.snac_player(snac_player),
	.joystick1(joydb_1),
	.joystick2(joydb_2),
	.joystick1_en(joydb_1ena),
	.joystick2_en(joydb_2ena)
);

wire [6:0] joy1_db9 = OSD_STATUS ? 7'd0 : {joydb_1[10], joydb_1[6], joydb_1[4], joydb_1[3:0]};
wire [6:0] joy2_db9 = OSD_STATUS ? 7'd0 : {joydb_2[10], joydb_2[6], joydb_2[4], joydb_2[3:0]};
wire [6:0] joy1     = joydb_1ena ? joy1_db9 : joy1_usb;
wire [6:0] joy2     = joydb_2ena ? joy2_db9 : joydb_1ena ? joy1_usb : joy2_usb;

wire [63:0] load_status_in;
wire load_status_set;
wire [1:0] plus_model;
wire [1:0] plus_model_requested;
wire       plus_mode;
// Declared ahead of the port connections that use them (see valid_model below).
wire reset_apply;
wire dan_eeprom_loaded;

hps_io #(.CONF_STR(CONF_STR), .VDNUM(2)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),

	.img_mounted(img_mounted),
	.img_size(img_size),
	.img_readonly(img_readonly),
	.sd_lba('{sd_lba,sd_lba}),
	.sd_rd(sd_rd),
	.sd_wr(sd_wr),
	.sd_ack(sd_ack),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_din('{sd_buff_din,sd_buff_din}),
	.sd_buff_wr(sd_buff_wr),

	.ps2_key(ps2_key),
	.ps2_mouse(ps2_mouse),

	.joystick_0(joy1_usb),
	.joystick_1(joy2_usb),

	.buttons(buttons),
	.status(status),
	.status_in({64'd0,load_status_in}),
	.status_set(load_status_set),
	.status_menumask(status_menumask),

	.forced_scandoubler(forced_scandoubler),
	.gamma_bus(gamma_bus),

	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_download(ioctl_download),
	.ioctl_index(file_index),
	.ioctl_file_ext(ioctl_file_ext),
	.ioctl_wait(ioctl_wait),

	.info_req(save_info_req),
	.info(save_info)
);

wire        tape_download = ioctl_download && (ioctl_index == 4);
// These two selects feed live reset and restore logic, so they are registered
// to keep the index compare off those timing paths. HPS sends the index in an
// earlier command than the one that raises ioctl_download, and holds it for
// the whole download.
reg         dan_index_sel = 1'b0;
reg         sna_index_sel = 1'b0;
always @(posedge clk_sys) begin
	dan_index_sel <= (ioctl_index == 5);
	sna_index_sel <= (ioctl_index == 6);
end
wire        dan_download = ioctl_download && dan_index_sel;
wire        dan_write_accepted;
wire        sna_download = ioctl_download && sna_index_sel;
wire  [1:0] classic_crtc_type;
wire        cart_download;
wire        cart_load_published;
wire        cart_ioctl_wait;

dandanator_loader_bounds dandanator_loader_bounds
(
	.dan_download(dan_download),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.write_accepted(dan_write_accepted)
);
wire [24:0] sna_mem_addr = ioctl_addr[24:0] - 25'h100;
// Once reset discards the parser, ignore the tail of the same upload.
// Only byte zero of a new image opens the stream. A held download still
// owns reset while the host finishes sending those bytes.
reg         sna_receiving = 0;
wire        sna_byte_wr = sna_download && ioctl_wr && !sna_parser_reset &&
                          (sna_receiving || ioctl_addr == 0);
always @(posedge clk_sys) begin
	if (!sna_download || sna_parser_reset) sna_receiving <= 0;
	else if (sna_byte_wr) sna_receiving <= 1;
end
wire        sna_header_wr = sna_byte_wr && (ioctl_addr < 27'h100);

wire [211:0] sna_cpu_dir;
// The selected video/GA header fields (10, 2E, 2F-3F, 40, 42, 43-54, 55,
// A9-B4) are decoded by rtl/plus/plus_sna_header.v instead of inline here, so
// the P8 fixture drives the same decoder from a real byte stream (B8-5).
wire  [4:0] sna_crtc_addr;
wire [143:0] sna_crtc_regs;
wire  [4:0] sna_ga_inksel;
wire [135:0] sna_ga_palette;
wire  [7:0] sna_ga_config;
// The Z80/PPI/PSG/RAM-config/memory-size header fields (11-2D, 41, 56-59,
// 5A-6A, 6B-6D) are decoded by rtl/sna_cpu_header.v instead of inline here,
// so the B18 round-trip fixture drives the same decoder from a real byte
// stream (B18 slice 2).
wire  [7:0] sna_ram_config;
wire  [7:0] sna_rom_select;
wire  [7:0] sna_ppi_a;
wire  [7:0] sna_ppi_b;
wire  [7:0] sna_ppi_c;
wire  [7:0] sna_ppi_control;
wire  [3:0] sna_psg_addr;
wire [127:0] sna_psg_regs;
wire  [15:0] sna_mem_size;
// A completed MEM1/CPC+ header promotes the remaining transfer to the
// classic 128K map. The header model is stable throughout the chunk phase.
wire  [1:0] sna_hdr_model;
wire        sna_chunk_force_128k;
wire  [1:0] sna_model = sna_chunk_force_128k ? 2'd0 : sna_hdr_model;
// B16 retains an applied Plus model even for classic snapshots. Write its
// RAM in bank 0 to match mem_bank at resume. When Plus is Off, a header
// that will select Plus at prepare already decodes to classic bank 0.
wire  [1:0] sna_ram_bank = plus_mode ? 2'd0 : sna_model;
wire  [2:0] sna_apply_cnt;
wire        sna_finish_pending;
wire        sna_start;
wire        sna_load, sna_load_armed;
wire        sna_hold;
wire        sna_busy;
wire        sna_v3;
wire        sna_owner_reset_hold;
reg         old_sna_download_reset = 1'b0;
reg   [2:0] cart_apply_cnt = 3'd0;
reg         cart_finish_pending = 1'b0;
reg         old_cart_download = 1'b0;
reg         old_cart_download_reset = 1'b0;

wire        sna_hsync;
wire        sna_crtc_vs;
wire        sna_crtc_adj;
wire  [7:0] sna_crtc_hcc;
wire  [6:0] sna_crtc_line;
wire  [4:0] sna_crtc_raster;
wire  [4:0] sna_crtc_vta;
wire  [3:0] sna_crtc_hsw;
wire  [3:0] sna_crtc_vsw;
wire  [1:0] sna_ga_vsdelay;
wire  [5:0] sna_ga_intcnt;
wire        sna_int_pending;

// Selected video / Gate-Array header decode, shared with sim/plus's P8
// fixture. `wr` is exactly the old inline condition: a header byte of the
// snapshot currently downloading.
// Core snapshot extension (header E8-FF and B8-CF): restart lead and
// profile-specific timing state. Foreign images give DEFAULT_LEAD and
// no private state. The motherboard checks the profile tag in CF.
wire         sna_ext_valid;
wire   [5:0] sna_lead;
wire [335:0] sna_ext;
wire [335:0] snap_ext;

plus_sna_header sna_header
(
	.clk(clk_sys),
	.sna_download(sna_download),
	.wr(sna_header_wr),
	.addr(ioctl_addr[7:0]),
	.data(ioctl_dout),

	.version(),
	.v3(sna_v3),

	.ga_inksel(sna_ga_inksel),
	.ga_palette(sna_ga_palette),
	.ga_config(sna_ga_config),
	.crtc_addr(sna_crtc_addr),
	.crtc_regs(sna_crtc_regs),
	.rom_select(sna_rom_select),

	.crtc_hcc(sna_crtc_hcc),
	.crtc_line(sna_crtc_line),
	.crtc_raster(sna_crtc_raster),
	.crtc_vta(sna_crtc_vta),
	.crtc_hsw(sna_crtc_hsw),
	.crtc_vsw(sna_crtc_vsw),
	.crtc_vs(sna_crtc_vs),
	.crtc_hs(sna_hsync),
	.crtc_adj(sna_crtc_adj),
	.ga_vsdelay(sna_ga_vsdelay),
	.ga_intcnt(sna_ga_intcnt),
	.int_pending(sna_int_pending),
	.ext_valid(sna_ext_valid),
	.lead(sna_lead),
	.ext_state(sna_ext)
);

// Declared before sna_cpu_header below: a port connection to a
// not-yet-declared name becomes a 1-bit implicit net in Quartus (Warning
// 10236, which CI rejects) instead of a forward reference.
function automatic [1:0] valid_model(input [1:0] requested);
	begin
		valid_model = (requested == 2'd3) ? 2'd0 : requested;
	end
endfunction

// Applied at reset_apply by hardware_apply_pending (instanced beside reset_apply).
wire [1:0] applied_model;
wire [2:0] applied_distributor;
wire [1:0] menu_model = valid_model(applied_model);

// Z80/PPI/PSG/RAM-config/memory-size header decode, shared with the B18
// save/reload fixture. `wr`/`addr`/`data` are exactly the old inline
// condition: a header byte of the snapshot currently downloading.
sna_cpu_header sna_cpu_header
(
	.clk(clk_sys),
	.sna_download(sna_download),
	.wr(sna_header_wr),
	.addr(ioctl_addr[7:0]),
	.data(ioctl_dout),
	.menu_model(menu_model),

	.cpu_dir(sna_cpu_dir),
	.ram_config(sna_ram_config),
	.ppi_a(sna_ppi_a),
	.ppi_b(sna_ppi_b),
	.ppi_c(sna_ppi_c),
	.ppi_control(sna_ppi_control),
	.psg_addr(sna_psg_addr),
	.psg_regs(sna_psg_regs),
	.mem_size(sna_mem_size),
	.model(sna_hdr_model)
);

wire [11:0] plus_sna_loop_cnt0;
wire [11:0] plus_sna_loop_cnt1;
wire [11:0] plus_sna_loop_cnt2;
wire [15:0] plus_sna_loop_addr0;
wire [15:0] plus_sna_loop_addr1;
wire [15:0] plus_sna_loop_addr2;
wire [11:0] plus_sna_pause_cnt0;
wire [11:0] plus_sna_pause_cnt1;
wire [11:0] plus_sna_pause_cnt2;
wire  [7:0] plus_sna_pause_presc0;
wire  [7:0] plus_sna_pause_presc1;
wire  [7:0] plus_sna_pause_presc2;
wire  [4:0] plus_sna_seq_state;

// SNA offsets 6B-6C give the full dump length in KiB. Only the first
// 128 KiB fit in RAM. Consume the rest before dispatching any chunks.
reg         sna_fixed_done = 0;
wire        sna_mem_wr = sna_byte_wr && !sna_fixed_done &&
                         (ioctl_addr >= 27'h100) && (ioctl_addr < 27'h20100);
wire        sna_chunk_wr;
wire [16:0] sna_chunk_addr;
wire  [7:0] sna_chunk_data;
wire        sna_rle_pending;
wire        sna_mem_abort;
wire        sna_cpc_plus_start;
wire        sna_cpc_plus_wr;
wire  [7:0] sna_cpc_plus_data;

wire        plus_sna_wr;
wire [13:0] plus_sna_addr;
wire  [7:0] plus_sna_data;
wire        plus_sna_active;
wire  [7:0] plus_sna_rmr2;
wire        plus_sna_unlock;
wire        plus_sna_ioctl_wait;
wire        plus_sna_busy;

wire sdram_ready;
assign ioctl_wait = !sdram_ready | romdl_wait | (sna_download && (sna_rle_pending || plus_sna_ioctl_wait)) | cart_ioctl_wait | tape_queue_wait;

// A 8MB bank is split to 2 halves
// Fist 4 MB is OS ROM + RAM pages + MF2 ROM
// Second 4 MB is max. 256 pages of HI rom

reg         boot_wr = 0;
reg  [22:0] boot_a;
reg   [1:0] boot_bank;
reg   [7:0] boot_dout;

wire        rom_lookup;
wire  [7:0] rom_slot;
wire        rom_present;

wire        rom_download;
wire        board_write, board_hold, board_refused;
wire        board_present, board_read;
wire  [8:0] board_write_page, board_read_page;
// Firmware language applied at the last reset_apply (0 English, 1 French,
// 2 Spanish, 3 Danish); the OSD request is status[40:39].
wire  [1:0] firmware_language;
// CPU SDRAM address before and after the firmware-language page remap.
wire [22:0] cpu_mem_a = mf2_rom_en ? {9'h0ff, cpu_addr[13:0]} : ram_a;
wire  [8:0] cpu_mem_page;
wire  [1:0] cpu_mem_bank;
// Upper ROMs supplied by the committed ROM set (.cro) to the running model.
wire [15:0] rom_set_upper;
wire        rom_set_skipped;
wire        cro_use_cart;
wire        cro_use_rom_set;
wire        cro_needs_classic;
wire [13:0] rom_route_dest_a_lo;
wire        rom_route_valid;
wire  [1:0] rom_route_initial_bank;
wire  [8:0] rom_route_dest_a_hi;
wire        rom_route_promote;
wire        rom_write_done = ce_ref && boot_wr && romdl_wait &&
                             !(rom_download && rom_route_promote && boot_bank == 2'd0);

plus_rom_board plus_rom_board
(
	.clk(clk_sys),
	.plus_computer(plus_model[1]),
	.clear(status[41]),
	.ioctl_download(ioctl_download),
	.ioctl_index(file_index),
	.ioctl_file_ext(ioctl_file_ext),
	.ioctl_addr(ioctl_addr),
	.ioctl_wr(ioctl_wr),
	.menu_slot(status[48:45]),
	.write_busy(romdl_wait),
	.write_byte(board_write),
	.write_page(board_write_page),
	.hold(board_hold),
	.refused(board_refused),
	.read_slot(snap_plus_romsel[4:0]),
	.present(board_present),
	.read_page(board_read_page)
);

classic_rom_loader classic_rom_loader
(
	.clk(clk_sys),
	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.ioctl_file_ext(ioctl_file_ext[15:0]),
	.ioctl_addr(ioctl_addr),
	.ioctl_wr(ioctl_wr),
	.ioctl_dout(ioctl_dout),
	.cold_boot_hold(status[0]),
	.menu_model(menu_model),
	.menu_slot(status[55:51]),
	.write_done(rom_write_done),
	.write_last_byte(&boot_a[13:0]),
	.write_commit(ce_ref && boot_wr && romdl_wait),
	.write_bank(boot_bank),
	.write_page(boot_a[22:14]),
	.reset_apply(reset_apply),
	.language_request(status[40:39]),
	.firmware_language(firmware_language),
	.read_enable(!plus_mode && !dan_ena),
	.read_bank(mem_bank),
	.read_page(cpu_mem_a[22:14]),
	.read_page_mapped(cpu_mem_page),
	.read_bank_mapped(cpu_mem_bank),
	.classic_mode(!plus_mode),
	.rom_set_upper(rom_set_upper),
	.rom_set_ignored(),
	.rom_set_skipped(rom_set_skipped),
	.cro_use_cart(cro_use_cart),
	.cro_use_rom_set(cro_use_rom_set),
	.cro_needs_classic(cro_needs_classic),
	.rom_download(rom_download),
	.addr_valid(rom_route_valid),
	.initial_bank(rom_route_initial_bank),
	.dest_a_hi(rom_route_dest_a_hi),
	.dest_a_lo(rom_route_dest_a_lo),
	.promote(rom_route_promote)
);

reg         romdl_wait = 0;
reg         old_download = 0;
wire        sna_begin = !old_download && sna_download;
// A later MEM1 or CPC+ header can select bank 0 only if all prior RAM
// writes went there. The streaming loader cannot relocate earlier writes.
reg         sna_can_promote = 1;

sna_chunks sna_chunks
(
	.clk(clk_sys),
	.start(sna_begin || sna_parser_reset),
	.can_promote(sna_can_promote),
	.download(sna_download),
	.wr(sna_byte_wr && sna_fixed_done),
	.data(ioctl_dout),
	.mem_ready(!romdl_wait),
	.mem_wr(sna_chunk_wr),
	.mem_addr(sna_chunk_addr),
	.mem_data(sna_chunk_data),
	.repeat_pending(sna_rle_pending),
	.abort_load(sna_mem_abort),
	.force_128k(sna_chunk_force_128k),
	.cpc_plus_start(sna_cpc_plus_start),
	.cpc_plus_wr(sna_cpc_plus_wr),
	.cpc_plus_data(sna_cpc_plus_data)
);

always @(posedge clk_sys) begin
	old_download <= ioctl_download;

	// hps_io streams consecutive bytes from zero and advances the address
	// again on stop. Remember the write at 256 + size * 1024 - 1, including
	// the final header byte itself when there is no standard RAM dump.
	if (sna_begin || sna_parser_reset) sna_fixed_done <= 0;
	else if (sna_byte_wr && ioctl_addr == {1'b0, sna_mem_size, 10'd255}) sna_fixed_done <= 1;

	if (sna_begin) sna_can_promote <= 1;
	else if ((sna_chunk_wr || sna_mem_wr) && sna_ram_bank != 0) sna_can_promote <= 0;

	// Both forms of snapshot RAM start at page 8 in the selected bank.
	if ((sna_chunk_wr && !sna_parser_reset) || sna_mem_wr) begin
		romdl_wait <= 1;
		boot_bank <= sna_ram_bank;
		boot_a <= {6'd1, sna_chunk_wr ? sna_chunk_addr : sna_mem_addr[16:0]};
		boot_dout <= sna_chunk_wr ? sna_chunk_data : ioctl_dout;
	end
	else if ((rom_download && ioctl_wr) || board_write || dan_write_accepted) begin
		romdl_wait <= 1;
		boot_dout <= ioctl_dout;
		boot_a[13:0] <= ioctl_addr[13:0];
		if (dan_write_accepted) begin
			boot_bank <= 2'b11;
			boot_a[22:14] <= ioctl_addr[22:14];
		end
		else if (board_write) begin
			boot_bank     <= 2'd1;
			boot_a[22:14] <= board_write_page;
		end
		else if (rom_route_valid) begin
			boot_bank     <= rom_route_initial_bank;
			boot_a[22:14] <= rom_route_dest_a_hi;
			boot_a[13:0]  <= rom_route_dest_a_lo;
		end
		else romdl_wait <= 0;
	end

	if(ce_ref) begin
		boot_wr <= romdl_wait && sdram_ready;
		if(boot_wr & romdl_wait) begin
			boot_wr <= 0;
			// load expansion ROM into both banks if manually loaded or boot name is boot.eXX
			if(rom_download && rom_route_promote && !boot_bank) boot_bank <= 1;
			else {boot_wr, romdl_wait} <= 0;
		end
	end

	old_cart_download <= cart_download;
	if(old_cart_download & ~cart_download) cart_finish_pending <= 1'b1;
	if(cart_finish_pending && !cart_service_busy) begin
		cart_finish_pending <= 1'b0;
		cart_apply_cnt <= 3'd7;
	end
	else if(cart_apply_cnt) cart_apply_cnt <= cart_apply_cnt - 1'd1;
end

sna_apply sna_apply
(
	.clk(clk_sys),
	.sna_download(sna_download),
	.romdl_wait(romdl_wait),
	.boot_wr(boot_wr),
	.sna_rle_pending(sna_rle_pending),
	.sna_abort(sna_parser_reset || !sna_fixed_done || sna_mem_abort),
	.plus_sna_busy(plus_sna_busy),
	.phase_ready(cclk_en_n),
	.lead(sna_lead),
	.finish_pending(sna_finish_pending),
	.apply_cnt(sna_apply_cnt),
	.sna_start(sna_start),
	.sna_load(sna_load),
	.sna_load_armed(sna_load_armed),
	.sna_hold(sna_hold),
	.sna_busy(sna_busy),
	.owner_reset_hold(sna_owner_reset_hold)
);


// Model selection precedes owner reset release and sna_start. Do not wait for
// Main's asynchronous status echo: the local model feeds every Plus consumer.
wire plus_no_cartridge;
plus_load_model load_model
(
 .clk(clk_sys),
 .status(status),
 .reset_apply(reset_apply),
 .fn_toggle(Fn[1]),
 .cpr_apply(cart_load_published),
 .cpr_image_valid(cart_image_valid),
 .sna_download(sna_download),
 .sna_header_wr(sna_header_wr),
 .sna_addr(ioctl_addr[7:0]),
 .sna_data(ioctl_dout),
 .sna_prepare(!sna_parser_reset && sna_apply_cnt == 3'd5),
 .plus_model(plus_model),
 .plus_model_requested(plus_model_requested),
 .status_in(load_status_in),
 .status_set(load_status_set),
 .no_cartridge(plus_no_cartridge)
);


//////////////////////////////////////////////////////////////////////////

wire        mem_wr;
wire        mem_rd;
wire [22:0] ram_a;
wire  [7:0] ram_dout;

// Plus cartridge memory service -> SDRAM held-request port. Declared ahead
// of both the sdram instance and the service instance below.
wire        cart_mem_req, cart_mem_write, cart_mem_ack, cart_mem_grant;
wire  [1:0] cart_mem_bank;
wire [22:0] cart_mem_addr;
wire  [7:0] cart_mem_wdata, cart_mem_rdata;
wire        cart_image_valid;
wire        cart_service_busy;

// B18 SNA save. The save stream shares the SDRAM cartridge port with the
// cartridge memory service through sna_cart_mux (sdram_cart_*), and reads
// machine state from the motherboard and u765 observation ports. Declared
// here, ahead of the sdram, u765 and motherboard instances; the save logic
// itself sits below the SSM marker.
wire        save_cart_req, save_cart_ack;
wire  [1:0] save_cart_bank;
wire [22:0] save_cart_addr;
wire        sdram_cart_req, sdram_cart_wr, sdram_cart_ack, sdram_cart_grant;
wire  [1:0] sdram_cart_bank;
wire [22:0] sdram_cart_addr;
wire  [7:0] sdram_cart_din;

wire  [4:0] snap_ga_inksel, snap_ga_border;
wire [79:0] snap_ga_inkr;
wire        snap_ga_hromen, snap_ga_lromen;
wire  [1:0] snap_ga_mode;
wire  [5:0] snap_ga_intcnt;
wire  [4:0] snap_ga_hcnt;
wire        snap_ga_int_n;
wire  [4:0] snap_crtc_addr;
wire [143:0] snap_crtc_regs;
wire  [7:0] snap_crtc_hcc;
wire  [6:0] snap_crtc_row;
wire  [4:0] snap_crtc_line, snap_crtc_c5;
wire        snap_crtc_in_adj;
wire  [3:0] snap_crtc_hsc;
wire        snap_crtc_hsync, snap_crtc_vsync_r;
wire  [3:0] snap_crtc_vsw_elapsed;
`ifdef SSM_S_PASSIVE_TRACE
wire [6:0] s_trace_crtc_state;
`ifdef SSM_DT_PASSIVE_TRACE
wire [3:0] dt_trace_state;
`endif
`endif
wire  [2:0] snap_mmu_rammap;
wire  [4:0] snap_mmu_rampage;
wire  [7:0] snap_mmu_rom_select_shadow;
wire  [7:0] snap_ppi_porta_in, snap_ppi_portb_in, snap_ppi_opc_r, snap_ppi_mode;
wire  [7:0] snap_psg_addr;
wire [127:0] snap_psg_regs;
wire  [7:0] snap_printer_data;
wire  [7:0] snap_pcn_a, snap_pcn_b;
wire [211:0] cpu_reg;
wire        cpu_insn_start, cpu_halt_n;
wire        save_hold;
wire        save_spr_rd;
wire [10:0] save_spr_addr;
wire  [7:0] save_spr_rdata;
wire        snap_dma_idle;
wire [1023:0] snap_asic;
wire [12:0] snap_plus_mapping;
wire  [7:0] snap_plus_romsel;

wire [15:0] vram_dout;
wire        vram_ready;
wire [14:0] vram_addr;

// Plus model decode outputs are declared before the SDRAM bank select (HF-3).
// plus_model comes from load_model: the menu value applied at reset_apply, or
// a cartridge/SNA load selection made while the applied model was Off.
wire       plus_ram_128k;
wire       plus_has_fdc;
wire       plus_has_tape;

// RAM bank for the running machine (HF-3). In Plus mode all Plus models
// (6128+, GX4000, 464+) use bank 0 where Plus RAM and SNA snapshot data
// reside; .ram64k on the motherboard instance configures whether the 128K
// banking expansion is active. In classic mode the bank follows `model` with
// the `sna_start` bridge on the snapshot restore edge, ahead of the restored
// opcode fetch.
wire [1:0] classic_bank = sna_start ? sna_model : model;
wire [1:0] mem_bank = plus_mode ? 2'b00 : classic_bank;

// Mark each upper ROM bank actually written, including both writes when
// a legacy expansion is copied into the two classic disk-model banks.
rom_presence_map rom_presence (
	.clk(clk_sys),
	.mark(ce_ref && boot_wr && romdl_wait && boot_a[22]),
	.write_bank(boot_bank),
	.write_slot(boot_a[21:14]),
	.read_bank(classic_bank),
	.lookup(rom_lookup),
	.read_slot(rom_slot),
	.rom_set_upper(rom_set_upper),
	.present(rom_present)
);

sdram sdram
(
	.*,

	.init(~lock_sys),
	.ready(sdram_ready),
	.clk(clk_sys),
	.clkref(ce_ref),

	.oe  (reset ? 1'b0      : mem_rd & ~mf2_ram_en & ~plus_cart_own & ~plus_aspage_sel),
	.we  (reset ? boot_wr   : mem_wr & ~mf2_ram_en & ~mf2_rom_en & ~plus_aspage_sel),
	.addr(reset ? boot_a    : board_read ? {board_read_page, cpu_addr[13:0]} :
	      (dan_ena && !mf2_rom_en) ? {4'd0, dan_bank, cpu_addr[13:0]} : {cpu_mem_page, cpu_mem_a[13:0]}),
	.bank(reset ? boot_bank : board_read ? 2'd1 : dan_ena ? 2'b11 : cpu_mem_bank),
	.din (reset ? boot_dout : cpu_dout),
	.dout(ram_dout),
	// Cartridge memory service (P-1 contract, production-connected at P0).
	// The service owns all cartridge region policy; the controller sees a
	// generic held request. The SNA save borrows the same port
	// through sna_cart_mux; cart_dout is shared, the acknowledge is not.
	.cart_req(sdram_cart_req),
	.cart_wr(sdram_cart_wr),
	.cart_bank(sdram_cart_bank),
	.cart_addr(sdram_cart_addr),
	.cart_din(sdram_cart_din),
	.cart_dout(cart_mem_rdata),
	.cart_ack(sdram_cart_ack),
	.cart_grant(sdram_cart_grant),
	.vram_bank(mem_bank),
	.vram_addr({2'b10,vram_addr,1'b0}),
	.vram_dout(vram_dout),
	.vram_ready(vram_ready),

	.tape_addr(tape_sdram_addr),
	.tape_din(tape_din),
	.tape_dout(tape_dout),
	.tape_wr(tape_wr),
	.tape_wr_ack(tape_wr_ack),
	.tape_rd(tape_data_req ^ tape_data_ack),
	.tape_rd_ack(tape_data_ack)
);

reg [1:0] model = 2'd0;
reg reset = 1'b1;

// sysmem combines reset sources outside clk_sys. Sample its held request
// here so all owners see one level. Local apply and download timing stays
// in clk_sys, including the extra machine-reset register below.
(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *) reg reset_meta = 1'b1;
(* altera_attribute = {"-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS"} *) reg reset_sys = 1'b1;
always @(posedge clk_sys) begin
	reset_meta <= RESET;
	reset_sys <= reset_meta;
end

// Main releases the external reset while it reads the core ID and can parse a
// launcher before it raises status[0]. Hold reset across that gap. The first
// status[0] takes over and lasts until the saved options and boot files are in.
// Only FPGA configuration arms the hold. Main does not repeat status[0] after
// an external reset or PLL loss, so rearming there would strand the machine.
// Keep the hold out of ioctl_wait, which would stall the releasing command.
reg startup_hold = 1'b1;
always @(posedge clk_sys) begin
	if (status[0]) startup_hold <= 1'b0;
end

// SDRAM initialization is a full machine reset, so the CPU, ASIC and loaders agree.
wire reset_request = startup_hold | reset_sys | status[0] | status[32] | status[41] | buttons[1] | key_reset;
assign reset_apply = reset_request | !sdram_ready;
// The shared CRO stream uses the boot writer under cart_download reset.
// Exclude it from reset_base, which also resets the cartridge parser/service.
wire reset_base_request = reset_request | (rom_download && !cart_download) | board_hold | dan_download | sna_owner_reset_hold;
wire reset_base = reset_base_request | !sdram_ready;
wire cart_reset_hold = cart_download | cart_finish_pending |
                       (old_cart_download_reset & ~cart_download) | (cart_apply_cnt != 3'd0);
wire [1:0] classic_crtc_applied;
wire apply_pending;

hardware_apply_pending hardware_apply
(
	.clk(clk_sys),
	.reset_apply(reset_apply),
	.model_requested(status[5:4]),
	.distributor_requested(status[44:42]),
	.model(applied_model),
	.distributor(applied_distributor),
	.crtc_requested(status[3:2]),
	.crtc_applied(classic_crtc_applied),
	.plus_model_requested(plus_model_requested),
	.plus_model_applied(plus_model),
	.language_requested(status[40:39]),
	.language_applied(firmware_language),
	.apply_pending(apply_pending)
);

classic_crtc_select classic_crtc_selector
(
	.clk(clk_sys),
	.reset_apply(reset_apply),
	.requested(status[3:2]),
	.sna_busy(sna_busy),
	.crtc_type(classic_crtc_type),
	.applied_request(classic_crtc_applied)
);

// The SNA parser owns its download lifecycle.  In particular it must remain
// live while sna_download is asserted and retain its CPC+ RMR2/unlock shadows
// through sna_finish_pending/sna_apply_cnt until the delayed apply pulses.
// Other reset/download sources still discard an incomplete or retained SNA.
wire sna_parser_reset = reset_apply | rom_download | board_hold | dan_download | cart_reset_hold;

wire plus_asic_reset = sna_parser_reset | (sna_download & ~old_sna_download_reset);

always @(posedge clk_sys) begin
	if(sna_start) model <= sna_model;
	else if(reset) model <= menu_model;
	old_sna_download_reset <= sna_download;
	old_cart_download_reset <= cart_download;
	reset <= reset_base | cart_reset_hold;
end

////////////////////// CDT playback ///////////////////////////////

// B8-7: the download write queue (held request, queued payload/address,
// ioctl backpressure, drain-held address ownership) lives in
// rtl/tape_write_queue.v so the physical-DQ fixture executes the same seam.
wire [22:0] tape_last_addr;
wire  [7:0] tape_din;
wire        tape_wr;
wire        tape_wr_ack;
wire [22:0] tape_sdram_addr;
wire        tape_queue_wait;
wire        tape_queue_pending;
wire        tape_read;
wire        tape_running;
wire        tape_data_req;
wire        tape_data_ack;
reg         tape_reset;
wire  [7:0] tape_dout;
reg  [22:0] tape_play_addr;
wire        tape_motor;

// The tape image belongs to the host. A memory stall restarts the
// player but must not eject the image or lose an acknowledged byte.
// Hold the cold reset until startup. Explicit resets still eject.
reg tape_queue_reset = 1'b1;
always @(posedge clk_sys) begin
	if (reset_base_request | cart_reset_hold) tape_queue_reset <= 1;
	else if (sdram_ready) tape_queue_reset <= 0;
end

tape_write_queue tape_queue
(
	.clk(clk_sys),
	.reset(tape_queue_reset),
	.clear(tape_queue_reset | Fn[2]),
	.tape_download(tape_download),
	.ioctl_wr(ioctl_wr),
	.ioctl_dout(ioctl_dout),
	.ioctl_addr(ioctl_addr),
	.tape_wr_ack(tape_wr_ack),
	.tape_play_addr(tape_play_addr),
	.tape_wr(tape_wr),
	.tape_din(tape_din),
	.tape_queued_addr(tape_last_addr),
	.tape_addr(tape_sdram_addr),
	.tape_wait(tape_queue_wait),
	.tape_pending(tape_queue_pending)
);

always @(posedge clk_sys) begin
	reg old_tape_ack;
	reg old_dan_download;

	old_tape_ack <= tape_data_ack;

	if (reset | Fn[2]) begin
		tape_play_addr <= 0;
		tape_reset <= 1;
	end
	else begin
		tape_reset <= 0;
		// B8-7: keep download address ownership and the player reset until
		// the pending write drains, even if the download ends first.
		if (tape_download | tape_queue_pending) begin
			tape_play_addr <= 0;
			tape_reset <= 1;
		end
		else if ((old_tape_ack ^ tape_data_ack) && (tape_play_addr < tape_last_addr)) begin
			tape_play_addr <= tape_play_addr + 1'd1;
		end
	end
end

tzxplayer #(
	.NORMAL_PILOT_LEN(2000),
	.NORMAL_SYNC1_LEN(855),
	.NORMAL_SYNC2_LEN(855),
	.NORMAL_ZERO_LEN(855),
	.NORMAL_ONE_LEN(1710),
	.HEADER_PILOT_PULSES(4095),
	.NORMAL_PILOT_PULSES(4095)
)
tzxplayer (
	.clk(clk_sys),
	.ce(1),
	.restart_tape(tape_reset),
	.host_tap_in(tape_dout),
	.tzx_req(tape_data_req),
	.tzx_ack(tape_data_ack),
	.cass_read(tape_read),
	.cass_motor(tape_motor),
	.cass_running(tape_running)
);

wire progress_pix;

progressbar progressbar(
	.clk(clk_sys),
	.ce_pix(ce_16),
	.hblank(hbl),
	.vblank(vbl),
	.enable(tape_running & st_progressbar),
	.current(tape_play_addr),
	.max(tape_last_addr),
	.pix(progress_pix)
);

wire tape_ready = tape_last_addr && (tape_play_addr <= tape_last_addr);
wire tape_led = act_cnt[24] ? act_cnt[23:16] > act_cnt[7:0] : act_cnt[23:16] <= act_cnt[7:0];

reg [24:0] act_cnt;
always @(posedge clk_sys) if((tape_ready & tape_motor) || ~act_cnt[24] || act_cnt[23:0]) act_cnt <= act_cnt + 1'd1;

//////////////////////////////////////////////////////////////////////////

// Classic and Plus FDC port selections are intentionally kept in one shared
// decoder so the production path and its focused test use the same equations.
// NFDC/NMOTOR are ASIC-generated on Plus: their I/O qualification sees
// IC116-shaped IORQ. Expansion peripherals retain raw io_rd/io_wr below.
// This follows board wiring; A13=0 FDC alias timing is not independently measured.
wire fdc_io_rd = rd & asic_iorq;
wire fdc_io_wr = wr & asic_iorq;
wire fdc_motor_sel;
wire [7:0] fdc_dout = (u765_sel & fdc_io_rd) ? u765_dout : 8'hFF;

reg motor = 0;
always @(posedge clk_sys) begin
	reg old_wr;
	
	old_wr <= fdc_io_wr;
	if (reset) begin
		motor <= 1'b0;
	end else if(~old_wr && fdc_io_wr && fdc_motor_sel) begin
		motor <= cpu_dout[0];
	end
end

wire [7:0] u765_dout;
wire       u765_sel;

plus_fdc_decode fdc_decode
(
	.addr(cpu_addr),
	.plus_mode(plus_mode),
	.plus_has_fdc(plus_has_fdc),
	.fdc_disabled(status[17]),
	.motor_sel(fdc_motor_sel),
	.u765_sel(u765_sel)
);

reg  [1:0] u765_ready = 0;
always @(posedge clk_sys) if(img_mounted[0]) u765_ready[0] <= |img_size;
always @(posedge clk_sys) if(img_mounted[1]) u765_ready[1] <= |img_size;

u765 u765
(
	.reset(reset),

	.clk_sys(clk_sys),
	.ce(ce_u765),
	
	.fast(status[16]),

	// CPC I/O map: A0 selects status/data on reads, but both A0 write
	// aliases address the uPD765 data register.
	.a0(cpu_addr[0] | (u765_sel & fdc_io_wr)),
	.ready(u765_ready),
	.motor({motor,motor}),
	.available(2'b11),
	.nRD(~(u765_sel & fdc_io_rd)),
	.nWR(~(u765_sel & fdc_io_wr)),
	.din(cpu_dout),
	.dout(u765_dout),

	.img_mounted(img_mounted),
	.img_size(img_size[31:0]),
	.img_wp(img_readonly),
	.sd_lba(sd_lba),
	.sd_rd(sd_rd),
	.sd_wr(sd_wr),
	.sd_ack(|sd_ack),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_din(sd_buff_din),
	.sd_buff_wr(sd_buff_wr),
	.snap_pcn_a(snap_pcn_a),
	.snap_pcn_b(snap_pcn_b)
);

/////////////////////////////////////////////////////////////////////////
///////////////////////////// Multiface Two /////////////////////////////
/////////////////////////////////////////////////////////////////////////

wire  [7:0] mf2_dout = (mf2_ram_en & mem_rd) ? mf2_ram_out : 8'hFF;

reg         mf2_nmi = 0;
reg         mf2_en = 0;
reg         mf2_hidden = 0;
reg   [7:0] mf2_ram[8192];
wire        mf2_ram_en = mf2_en & cpu_addr[15:13] == 3'b001;
wire        mf2_rom_en = mf2_en & cpu_addr[15:13] == 3'b000;
reg   [4:0] mf2_pen_index;
reg   [3:0] mf2_crtc_register;
logic [12:0] mf2_store_addr;
reg  [12:0] mf2_ram_a;
reg         mf2_ram_we;
reg   [7:0] mf2_ram_in, mf2_ram_out;

always_comb begin
	casex({ cpu_addr[15:8], cpu_dout[7:6] })
		{ 8'h7f, 2'b00 }: mf2_store_addr = 13'h1fcf;  // pen index
		{ 8'h7f, 2'b01 }: mf2_store_addr = mf2_pen_index[4] ? 13'h1fdf : { 9'h1f9, mf2_pen_index[3:0] }; // border/pen color
		{ 8'h7f, 2'b10 }: mf2_store_addr = 13'h1fef; // screen mode
		{ 8'h7f, 2'b11 }: mf2_store_addr = 13'h1fff; // banking
		{ 8'hbc, 2'bXX }: mf2_store_addr = 13'h1cff; // CRTC register select
		{ 8'hbd, 2'bXX }: mf2_store_addr = { 9'h1db, mf2_crtc_register[3:0] }; // CRTC register value
		{ 8'hf7, 2'bXX }: mf2_store_addr = 13'h17ff; //8255
		{ 8'hdf, 2'bXX }: mf2_store_addr = 13'h1aac; //upper rom
		default: mf2_store_addr = 0;
	endcase
end

always @(posedge clk_sys) begin
	if (mf2_ram_we) begin
		mf2_ram[mf2_ram_a] <= mf2_ram_in;
		mf2_ram_out <= mf2_ram_in;
	end
	else mf2_ram_out <= mf2_ram[mf2_ram_a];
end

// status[15:14]: 0 Disabled (default), 1 Enabled, 2 Hidden; 3 is unused.
wire mf2_disabled = status[15] == status[14];
wire mf2_start_hidden = status[15:14] != 2'b01;

always @(posedge clk_sys) begin
	reg old_key_nmi, old_m1, old_io_wr;

	old_key_nmi <= key_nmi;
	old_m1 <= m1;
	old_io_wr <= io_wr;

	if (reset) begin
		mf2_en <= 0;
		mf2_hidden <= mf2_start_hidden;
		mf2_nmi <= 0;
	end

	if(~old_key_nmi & key_nmi & ~mf2_en & ~mf2_disabled) mf2_nmi <= 1;
	if (mf2_nmi & ~old_m1 & m1 & (cpu_addr == 'h66)) begin
		mf2_en <= 1;
		mf2_hidden <= 0;
		mf2_nmi <= 0;
	end
	if (mf2_en & ~old_m1 & m1 & cpu_addr == 'h65) begin
		mf2_hidden <= 1;
	end

	if (~old_io_wr & io_wr & cpu_addr[15:2] == 14'b11111110111010) begin //fee8/feea
		mf2_en <= ~cpu_addr[1] & ~mf2_hidden & ~mf2_disabled;
	end else if (~old_io_wr & io_wr & |mf2_store_addr[12:0]) begin //store hw register in MF2 RAM
		if (cpu_addr[15:8] == 8'h7f & cpu_dout[7:6] == 2'b00) mf2_pen_index <= cpu_dout[4:0];
		if (cpu_addr[15:8] == 8'hbc) mf2_crtc_register <= cpu_dout[3:0];
		mf2_ram_a <= mf2_store_addr;
		mf2_ram_in <= cpu_dout;
		mf2_ram_we <= 1;
	end else if (mem_wr & mf2_ram_en) begin //normal MF2 RAM write
		mf2_ram_a <= ram_a[12:0];
		mf2_ram_in <= cpu_dout;
		mf2_ram_we <= 1;
	end else begin //MF2 RAM read
		mf2_ram_a <= ram_a[12:0];
		mf2_ram_we <=0;
	end

end

//////////////////////////////////////////////////////////////////////

wire        playcity_ena = status[24];
wire  [7:0] playcity_dout;
wire  [7:0] playcity_audio_l, playcity_audio_r;
wire        playcity_int_n, playcity_nmi;

playcity playcity
(
	.clock(clk_sys),
	.reset(reset),
	.ena(playcity_ena),
	.phi_n(phi_n),
	.phi_en(phi_en_n),
	.addr(cpu_addr),
	.din(cpu_dout),
	.dout(playcity_dout),
	.cpu_di(cpu_din),
	.m1_n(~m1),
	.iorq_n(~iorq),
	.rd_n(~rd),
	.wr_n(~wr),
	.int_n(playcity_int_n),
	.nmi(playcity_nmi),
	.cursor(cursor),
	.audio_l(playcity_audio_l),
	.audio_r(playcity_audio_r)
);

//////////////////////////////////////////////////////////////////////

wire mouse_rd = io_rd & ~status[19];

wire [7:0] kmouse_dout;
kempston_mouse kmouse
(
	.clk_sys(clk_sys),
	.reset(reset),
	.ps2_mouse(ps2_mouse),
	.addr({cpu_addr[0], ~cpu_addr[4] & ~cpu_addr[10] & mouse_rd, cpu_addr[8]}),
	.dout(kmouse_dout)
);

wire [7:0] smouse_dout;
symbiface_mouse smouse
(
	.clk_sys(clk_sys),
	.reset(reset),
	.ps2_mouse(ps2_mouse),
	.sel((cpu_addr == 16'hFD10) & mouse_rd),
	.dout(smouse_dout)
);

wire [7:0] mmouse_dout;
multiplay_mouse mmouse
(
	.clk_sys(clk_sys),
	.reset(reset),
	.ps2_mouse(ps2_mouse),
	.sel((cpu_addr[15:4] == 12'hF99) & ~cpu_addr[3] & mouse_rd),
	.addr(cpu_addr[2:0]),
	.dout(mmouse_dout)
);

wire [6:0] amouse_dout;
amx_mouse amx_mouse
(
	.clk_sys(clk_sys),
	.reset(reset),
	.ps2_mouse(ps2_mouse),
	.sel(joy1_sel),
	.dout(amouse_dout)
);

/////////////////////////////////////////////////////////////////////////

wire [15:0] cpu_addr;
wire  [7:0] cpu_dout;
wire        phi_n, phi_en_p, phi_en_n, cclk_en_n;
wire        m1, key_nmi, key_reset;
wire        ssm_m1_fetch;
wire  [7:0] ssm_bus_data;
wire [20:0] ssm_sync_observation;
wire        rd, wr, iorq, asic_iorq;
wire        mreq;
wire native_frame_field, full_phase_valid;
wire [11:0] full_phase_rgb;
wire        field;
wire        cursor;
wire  [9:0] Fn;
wire        tape_rec;
wire  [1:0] mode;
wire        joy1_sel;

wire        plus_cart_valid, plus_cart_ready, plus_cart_granted;
wire  [4:0] plus_cart_page;
wire [13:0] plus_cart_offset;
wire  [7:0] plus_cart_data;
wire        plus_cart_own, plus_cart_stall;
wire  [7:0] plus_cart_dout;
wire  [7:0] plus_io_bus_byte;
wire        plus_asic_unlocked;

// Cartridge-owned reads bypass the wired-AND entirely: the SDRAM main port
// is not asked for those cycles (see the sdram oe term below), so ram_dout
// holds stale bytes that must not participate. Classic mode never owns a
// cycle, so the mux reduces to the historical chain.
wire  [7:0] cpu_din_bus = ram_dout & mf2_dout & fdc_dout & kmouse_dout & smouse_dout & mmouse_dout & playcity_dout;
wire  [7:0] cpu_din = plus_vec_valid ? plus_vec_byte :
                      plus_asic_rd   ? plus_asic_dout :
                      plus_cart_own  ? plus_cart_dout : cpu_din_bus;
wire NMI = playcity_nmi | mf2_nmi;
wire        IRQ = ~playcity_int_n;

wire io_rd = rd & iorq;
wire io_wr = wr & iorq;
wire romen;
wire ready;

plus_model_select plus_model_decoder
(
	.plus_model(plus_model),
	.plus_mode(plus_mode),
	.ram_128k(plus_ram_128k),
	.has_fdc(plus_has_fdc),
	.has_tape(plus_has_tape)
);

// Media controls and ROM loaders follow the running model. The classic
// Hardware rows and Distributor follow the requested model.
plus_menu_capability_mask menu_capability_mask
(
	.en270p(en270p),
	.plus_mode(plus_mode),
	.plus_computer(plus_model[1]),
	.plus_has_fdc(plus_has_fdc),
	.plus_has_tape(plus_has_tape),
	.apply_pending(apply_pending),
	.dandanator_attached(dan_eeprom_loaded),
	.classic_requested(plus_model_requested == 2'd0),
	.gx4000_requested(plus_model_requested == 2'd1),
	.status_menumask(status_menumask)
);

//////////////////// Plus cartridge path (P0) ///////////////////////////

wire plus_gx4000 = (plus_model == 2'b01);

// CPC Plus BASIC configuration: /EXP low selects BASIC at logical ROM 0;
// ROM 7 remains disc firmware. High requests the ROM-0 disc auto-boot route.
// GX4000 ignores /EXP in the MMU. Keep its live decoder polarity unchanged.
// sim/plus/plus_mmu_test.cpp exercises both /EXP levels for ROM 0.
wire plus_exp_n = 1'b0;

plus_mmu plus_mmu
(
	.clk(clk_sys),
	.reset(reset),
	.plus_mode(plus_mode),
	.gx4000(plus_gx4000),
	.io_rd(rd & asic_iorq),
	.io_wr(wr & asic_iorq),
	.mem_rd(mem_rd),
	.A(cpu_addr),
	.D((rd & asic_iorq) ? plus_io_bus_byte : cpu_dout),
	.rom_en(romen),
	.exp_n(plus_exp_n),
	.board_present(board_present),
	.board_read(board_read),

	.cart_valid(plus_cart_valid),
	.cart_page(plus_cart_page),
	.cart_offset(plus_cart_offset),
	.cart_ready(plus_cart_ready),
	.cart_granted(plus_cart_granted),
	.cart_data(plus_cart_data),
	.cart_busy(cart_service_busy),

	.cart_own(plus_cart_own),
	.cart_stall(plus_cart_stall),
	.cart_dout(plus_cart_dout),

	// Captured since P0; consumed when the ASIC register page gains its
	// backing at P2.
	.asic_page_on(plus_aspage_on),
	.asic_unlocked(plus_asic_unlocked),

	.sna_load(sna_start),
	.sna_rmr2(plus_sna_rmr2),
	.sna_unlock(plus_sna_unlock),
	.sna_ga_config(sna_ga_config),
	.sna_romsel(sna_rom_select),
	.sna_seq_state(plus_sna_seq_state),
	.snap_romsel(snap_plus_romsel),
	.snap_mapping(snap_plus_mapping)
);

plus_sna_parser plus_sna_parser
(
	.clk(clk_sys),
	.reset(sna_parser_reset),
	.sna_download(sna_download),
	.cpc_plus_chunk_start(sna_cpc_plus_start),
	.cpc_plus_byte_wr(sna_cpc_plus_wr),
	.cpc_plus_byte_data(sna_cpc_plus_data),
	.ioctl_wait(plus_sna_ioctl_wait),
	.busy(plus_sna_busy),
	.asic_sna_wr(plus_sna_wr),
	.asic_sna_addr(plus_sna_addr),
	.asic_sna_data(plus_sna_data),
	.asic_sna_active(plus_sna_active),
	.asic_sna_rmr2(plus_sna_rmr2),
	.asic_sna_unlock(plus_sna_unlock),
	.asic_sna_loop_cnt0(plus_sna_loop_cnt0),
	.asic_sna_loop_cnt1(plus_sna_loop_cnt1),
	.asic_sna_loop_cnt2(plus_sna_loop_cnt2),
	.asic_sna_loop_addr0(plus_sna_loop_addr0),
	.asic_sna_loop_addr1(plus_sna_loop_addr1),
	.asic_sna_loop_addr2(plus_sna_loop_addr2),
	.asic_sna_pause_cnt0(plus_sna_pause_cnt0),
	.asic_sna_pause_cnt1(plus_sna_pause_cnt1),
	.asic_sna_pause_cnt2(plus_sna_pause_cnt2),
	.asic_sna_pause_presc0(plus_sna_pause_presc0),
	.asic_sna_pause_presc1(plus_sna_pause_presc1),
	.asic_sna_pause_presc2(plus_sna_pause_presc2),
	.asic_sna_seq_state(plus_sna_seq_state)
);

wire [7:0] plus_vec_byte;
wire       plus_vec_valid;
wire plus_aspage_on;
wire [7:0] plus_asic_dout;
wire       plus_asic_rd;
// The whole &4000-&7FFF window while the page is enabled: reads are
// answered by the motherboard's asic_regs instance and BOTH directions
// must be suppressed against main memory (no read/write-through,
// reference §2). Suppression follows the cartridge-owned-cycle pattern.
wire plus_aspage_sel = plus_mode & plus_aspage_on &
                       (mem_rd | mem_wr) & (cpu_addr[15:14] == 2'b01);

// The cartridge loader routes CPR and CRO into the same SDRAM service.
// ioctl_wait paces the stream while a cartridge write is outstanding.
wire        cart_load_begin;
wire        cart_load_preserve;
wire        cart_load_commit;
wire        cart_load_abort;
wire        cart_load_refused;
wire        cart_load_refused_classic;
wire        cart_load_valid;
wire [5:0]  cart_load_page;
wire [14:0] cart_load_offset;
wire [7:0]  cart_load_data;
wire        cart_load_ready;
wire        cart_load_error;
wire        cart_load_skipped;
wire [3:0]   cart_load_group_count;
wire [255:0] cart_load_group_numbers;
wire [151:0] cart_load_group_masks;

plus_cartridge_loader cartridge_loader
(
	.clk(clk_sys),
	.reset(reset_base),

	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.download(cart_download),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.cro_use_cart(cro_use_cart),
	.cro_use_rom_set(cro_use_rom_set),
	.cro_needs_classic(cro_needs_classic),
	.ioctl_wait(cart_ioctl_wait),

	.load_begin(cart_load_begin),
	.load_preserve(cart_load_preserve),
	.load_group_count(cart_load_group_count),
	.load_group_numbers(cart_load_group_numbers),
	.load_group_masks(cart_load_group_masks),
	.load_commit(cart_load_commit),
	.load_abort(cart_load_abort),
	.load_refused(cart_load_refused),
	.load_refused_classic(cart_load_refused_classic),
	.load_valid(cart_load_valid),
	.load_page(cart_load_page),
	.load_offset(cart_load_offset),
	.load_data(cart_load_data),
	.load_ready(cart_load_ready),
	.load_error(cart_load_error),
	.ignored_roms(),
	.load_skipped(cart_load_skipped)
);

plus_cartridge_memory cartridge_memory
(
	.clk(clk_sys),
	.cold_reset(reset_base),
	// B6: Reset & Detach Dandanator (R[32]) resets the machine and detaches
	// the Dandanator only. The Plus cartridge persists through that reset.
	.detach(1'b0),

	.load_begin(cart_load_begin),
	.load_preserve(cart_load_preserve),
	.load_group_count(cart_load_group_count),
	.load_group_numbers(cart_load_group_numbers),
	.load_group_masks(cart_load_group_masks),
	.load_commit(cart_load_commit),
	.load_abort(cart_load_abort),
	.load_valid(cart_load_valid),
	.load_page(cart_load_page),
	.load_offset(cart_load_offset),
	.load_data(cart_load_data),
	.load_ready(cart_load_ready),
	.load_error(cart_load_error),

	.cpu_valid(plus_cart_valid),
	.cpu_page(plus_cart_page),
	.cpu_offset(plus_cart_offset),
	.cpu_ready(plus_cart_ready),
	.cpu_granted(plus_cart_granted),
	.cpu_data(plus_cart_data),

	.load_published(cart_load_published),
	.image_valid(cart_image_valid),
	.busy(cart_service_busy),

	.mem_req(cart_mem_req),
	.mem_write(cart_mem_write),
	.mem_bank(cart_mem_bank),
	.mem_addr(cart_mem_addr),
	.mem_wdata(cart_mem_wdata),
	.mem_ack(cart_mem_ack),
	.mem_grant(cart_mem_grant),
	.mem_rdata(cart_mem_rdata)
);

wire [15:0] irq_taps;
Amstrad_motherboard #(.ENABLE_CRT_RESPONSE(ENABLE_CRT_RESPONSE)) motherboard
(
	.irq_taps(irq_taps),
	.reset(reset),
	.clk(clk_sys),
	.ce_16(ce_16),

	// Reserved until the Plus subsystems are integrated. Keeping these
	// explicit prevents the classic CPC model path from changing at P-2.
	.plus_mode(plus_mode),
	.plus_unlocked(plus_asic_unlocked),
	.plus_ram_128k(plus_ram_128k),
	.plus_has_fdc(plus_has_fdc),
	.plus_has_tape(plus_has_tape),

	// Plus cartridge-window reads hold the Z80 in WAIT while the cartridge
	// memory service fetches from SDRAM. Constant 0 in classic mode.
	.plus_mem_wait(plus_cart_stall),
	.plus_aspage_on(plus_aspage_on),
	.plus_asic_dout(plus_asic_dout),
	.plus_asic_rd(plus_asic_rd),
	.plus_vec_byte(plus_vec_byte),
	.plus_vec_valid(plus_vec_valid),

	.right_shift_mod(st_right_shift_mod),
	.keypad_mod(st_keypad_mod),
	.ps2_key(ps2_key),
	.joy1_sel(joy1_sel),
	.Fn(Fn),

	// The player coasts for 50 ms after motor-off. During that interval
	// a Fast CPU read and a tape read can take both SDRAM slots left
	// for a Plus DMA address change (sim/plus d5-tape-dma).
	.no_wait(status[6] & ~tape_motor & ~(plus_mode & tape_running)),
	.ppi_jumpers({1'b1, ~applied_distributor}),
	.crtc_type(classic_crtc_type),
	// 0 Full, 1 Raw pixels, 2 Raw CRT; private3 only when explicitly compiled.
	// Raw pixels keeps the whole Full acquisition tuple and changes only the
	// pixels; Raw CRT is the user-approved exception that sends raw geometry
	// to the single core video stream, so HDMI acquisition can become
	// unusable there.  The motherboard commits a changed selection at a safe
	// byte phase and reports it back as raw_crt.  See
	// hardware observations and
	// the integration test contract B1.
	.sync_filter(status[36:35]),
	.raw_crt(raw_crt),
	.native_cadence(native_cadence),
	.pixel_vblank(pixel_vblank),

	.sna_start(sna_start),
	.sna_load_armed(sna_load_armed),
	.sna_v3(sna_v3),
	.sna_cpu_dir(sna_cpu_dir),
	.sna_crtc_addr(sna_crtc_addr),
	.sna_crtc_regs(sna_crtc_regs),
	.sna_ga_inksel(sna_ga_inksel),
	.sna_ga_palette(sna_ga_palette),
	.sna_ga_config(sna_ga_config),
	.sna_ram_config(sna_ram_config),
	.sna_rom_select(sna_rom_select),
	.sna_ppi_a(sna_ppi_a),
	.sna_ppi_b(sna_ppi_b),
	.sna_ppi_c(sna_ppi_c),
	.sna_ppi_control(sna_ppi_control),
	.sna_psg_addr(sna_psg_addr),
	.sna_psg_regs(sna_psg_regs),

	.sna_hold(sna_hold),
	.save_hold(save_hold),
	.snap_spr_rd(save_spr_rd),
	.snap_spr_addr(save_spr_addr),
	.snap_spr_rdata(save_spr_rdata),
	.snap_dma_idle(snap_dma_idle),
	.snap_asic(snap_asic),
	.sna_hsync(sna_hsync),
	.sna_dma_loop_cnt0(plus_sna_loop_cnt0),
	.sna_dma_loop_cnt1(plus_sna_loop_cnt1),
	.sna_dma_loop_cnt2(plus_sna_loop_cnt2),
	.sna_dma_loop_addr0(plus_sna_loop_addr0),
	.sna_dma_loop_addr1(plus_sna_loop_addr1),
	.sna_dma_loop_addr2(plus_sna_loop_addr2),
	.sna_dma_pause_cnt0(plus_sna_pause_cnt0),
	.sna_dma_pause_cnt1(plus_sna_pause_cnt1),
	.sna_dma_pause_cnt2(plus_sna_pause_cnt2),
	.sna_dma_pause_presc0(plus_sna_pause_presc0),
	.sna_dma_pause_presc1(plus_sna_pause_presc1),
	.sna_dma_pause_presc2(plus_sna_pause_presc2),

	.sna_crtc_hcc(sna_crtc_hcc),
	.sna_crtc_line(sna_crtc_line),
	.sna_crtc_raster(sna_crtc_raster),
	.sna_crtc_vta(sna_crtc_vta),
	.sna_crtc_hsw(sna_crtc_hsw),
	.sna_crtc_vsw(sna_crtc_vsw),
	.sna_crtc_vs(sna_crtc_vs),
	.sna_crtc_adj(sna_crtc_adj),
	.sna_ga_vsdelay(sna_ga_vsdelay),
	.sna_ga_intcnt(sna_ga_intcnt),
	.sna_int_pending(sna_int_pending),
	.sna_ext_valid(sna_ext_valid),
	.sna_ext(sna_ext),
	.snap_ext(snap_ext),
	.sna_plus_chunk(plus_sna_active),

	.plus_sna_wr(plus_sna_wr),
	.plus_sna_addr(plus_sna_addr),
	.plus_sna_data(plus_sna_data),
	.plus_asic_reset(plus_asic_reset),

	.joy1((status[21] ? amouse_dout : 7'd0) | (status[18] ? joy2 : joy1)),
	.joy2(status[18] ? joy1 : joy2),

	.tape_in(tape_play),
	.tape_out(tape_rec),
	.tape_motor(tape_motor),

	.audio_l(audio_l),
	.audio_r(audio_r),

	.mode(mode),

	.hblank(hbl),
	.vblank(vbl),
	.hsync(hs),
	.vsync(vs),
	.red(r4),
	.green(g4),
	.blue(b4),
	.field(field),
	.frame_field(native_frame_field),
	.full_phase_valid(full_phase_valid),
	.full_phase_rgb(full_phase_rgb),

	.vram_din(vram_dout),
	.vram_ready(vram_ready),
	.vram_addr(vram_addr),

	.rom_lookup(rom_lookup),
	.rom_slot(rom_slot),
	.rom_present(rom_present),
	.ram64k(plus_mode ? !plus_ram_128k : (model != 2'd0)),
	.mem_rd(mem_rd),
	.mem_wr(mem_wr),
	.mem_addr(ram_a),
	.romen(romen),

	.ssm_m1_fetch(ssm_m1_fetch),
	.ssm_bus_data(ssm_bus_data),
	.ssm_sync_observation(ssm_sync_observation),

	.phi_n(phi_n),
	.phi_en_n(phi_en_n),
	.phi_en_p(phi_en_p),
	.cclk_en_n(cclk_en_n),
	.cpu_addr(cpu_addr),
	.cpu_dout(cpu_dout),
	.cpu_din(cpu_din),
	.iorq(iorq),
	.asic_iorq(asic_iorq),
	.mreq(mreq),
	.rd(rd),
	.wr(wr),
	.m1(m1),
	.io_bus_byte(plus_io_bus_byte),
	.ga_ready(ready),
	.nmi(NMI),
	.irq(IRQ),
	.cursor(cursor),

	.key_nmi(key_nmi),
	.key_reset(key_reset),

	.snap_ga_inksel(snap_ga_inksel),
	.snap_ga_border(snap_ga_border),
	.snap_ga_inkr(snap_ga_inkr),
	.snap_ga_hromen(snap_ga_hromen),
	.snap_ga_lromen(snap_ga_lromen),
	.snap_ga_mode(snap_ga_mode),
	.snap_ga_intcnt(snap_ga_intcnt),
	.snap_ga_hcnt(snap_ga_hcnt),
	.snap_ga_int_n(snap_ga_int_n),

	.snap_crtc_addr(snap_crtc_addr),
	.snap_crtc_regs(snap_crtc_regs),
	.snap_crtc_hcc(snap_crtc_hcc),
	.snap_crtc_row(snap_crtc_row),
	.snap_crtc_line(snap_crtc_line),
	.snap_crtc_c5(snap_crtc_c5),
	.snap_crtc_in_adj(snap_crtc_in_adj),
	.snap_crtc_hsc(snap_crtc_hsc),
	.snap_crtc_hsync(snap_crtc_hsync),
	.snap_crtc_vsync_r(snap_crtc_vsync_r),
	.snap_crtc_vsw_elapsed(snap_crtc_vsw_elapsed),
`ifdef SSM_S_PASSIVE_TRACE
 .s_trace_crtc_state(s_trace_crtc_state),
`ifdef SSM_DT_PASSIVE_TRACE
 .dt_trace_state(dt_trace_state),
`endif
`endif

	.snap_mmu_rammap(snap_mmu_rammap),
	.snap_mmu_rampage(snap_mmu_rampage),
	.snap_mmu_rom_select_shadow(snap_mmu_rom_select_shadow),

	.snap_ppi_porta_in(snap_ppi_porta_in),
	.snap_ppi_portb_in(snap_ppi_portb_in),
	.snap_ppi_opc_r(snap_ppi_opc_r),
	.snap_ppi_mode(snap_ppi_mode),

	.snap_psg_addr(snap_psg_addr),
	.snap_psg_regs(snap_psg_regs),

	.snap_printer_data(snap_printer_data),

	.cpu_reg(cpu_reg),
	.cpu_insn_start(cpu_insn_start),
	.cpu_halt_n(cpu_halt_n)
);

/////////////////////////////////Dandanator/////////////////////
wire [4:0] dan_bank;
wire dan_romdis;
wire dan_ramdis;
//wire [7:0] dan_databus;
wire dan_eeprom_nce;
wire dan_eeprom_nwr;
//wire dan_nnmi;
wire dan_ena;

plus_legacy_cart_gate legacy_cart_gate
(
	.clk(clk_sys),
	.plus_mode(plus_mode),
	.dandanator_download(dan_download),
	.dandanator_detach(status[32]),
	.dandanator_nce(dan_eeprom_nce),
	.dandanator_loaded(dan_eeprom_loaded),
	.dandanator_active(dan_ena)
);

CPC_Dandanator dandanator(
    .clk(clk_sys),
    .nRst(~reset),
    .ceP(phi_en_p),
    .ceN(phi_en_n),
    
    .Button(1'b1),
    .Button2(1'b1),
    
    .nRomEn(~romen),
    .nM1(~m1),
    .nMreq(~mreq),
    .nWr(~wr),
    .nRd(~rd),
    .Rdy(ready),
    .A15(cpu_addr[15]),
    .A14(cpu_addr[14]),
    .A13(cpu_addr[13]),
    .DataBusIn(cpu_din),
    //.DataBusOut(dan_databus),
    .DataBusOut(),
    .EXP(),
    
    //.nNMI(dan_nnmi),
	.nNMI(),
    .Romdis(dan_romdis),
    .Ramdis(dan_ramdis),
    .nEp_Ce(dan_eeprom_nce),
    .nEp_Wr(dan_eeprom_nwr),
    .Ep_A18_14(dan_bank),
    
    .CHG_Txd(1'b1),
    .CHG_Rxd()
);
//////////////////////////////////////////////////////////////////////

assign CLK_VIDEO = clk_sys;

wire [3:0] b4, g4, r4;
wire hs, vs, hbl, vbl;
// One applied motherboard mode controls the complete production output chain.
wire raw_crt, native_cadence, pixel_vblank, en270p;
// B4 phase 2 observation tap. Outputs only; with no recorder compiled in they
// are unconnected and synthesis removes them, so the default build is exactly
// the phase 1 build.
wire obs_ce_pix, obs_hs, obs_vs, obs_hbl, obs_vbl, obs_field, obs_native_cadence;
wire [7:0] obs_r, obs_g, obs_b;
wire [7:0] obs_applied_config;
wire [1:0] view_mode;
wire [3:0] view_r4, view_g4, view_b4;
wire view_plus_mode, view_raw_crt, view_native_cadence, view_pixel_vblank;
wire view_hs, view_vs, view_hbl, view_vbl, view_field, view_progress_pix;
amstrad_video_presentation video_presentation (
    .clk(CLK_VIDEO), .rgb_in({r4,g4,b4}),
    .full_phase_rgb(full_phase_rgb), .full_phase_valid(full_phase_valid),
    .plus_in(plus_mode), .mode_in(mode), .raw_crt_in(raw_crt),
    .native_cadence_in(native_cadence), .pixel_vblank_in(pixel_vblank),
    .field_in(field), .frame_field_in(native_frame_field), .progress_in(progress_pix),
    .hs_in(hs), .vs_in(vs), .hblank_in(hbl), .vblank_in(vbl),
    .rgb_out({view_r4,view_g4,view_b4}), .plus_out(view_plus_mode), .mode_out(view_mode),
    .raw_crt_out(view_raw_crt), .native_cadence_out(view_native_cadence), .pixel_vblank_out(view_pixel_vblank),
    .field_out(view_field), .frame_field_out(VGA_F1), .progress_out(view_progress_pix),
    .hs_out(view_hs), .vs_out(view_vs), .hblank_out(view_hbl), .vblank_out(view_vbl)
);
// TEST BUILD ONLY: cold startup diagnostic. Only the final RGB triplet is overlaid.
wire [23:0] irq_rgb;
wire irq_paint, irq_white;
cold_irq_observer irq_probe (
    .clk(clk_sys), .st0(status[0]), .reset(reset), .ready(sdram_ready),
    .rom(rom_download), .downloading(ioctl_download), .idx(ioctl_index),
    .model(plus_model), .ga(irq_taps), .m1(m1), .io_req(iorq), .board_io(asic_iorq),
    .opcode(ssm_m1_fetch), .own(plus_cart_own), .pc(cpu_addr), .data(ssm_bus_data),
    .ce(CE_PIXEL), .de(VGA_DE), .vs(VGA_VS), .paint(irq_paint), .white(irq_white)
);
assign {VGA_R,VGA_G,VGA_B} = irq_paint ? {24{irq_white}} : irq_rgb;

amstrad_video_output video_output (
    .CLK_VIDEO(CLK_VIDEO), .ce_16(ce_16),
    .raw_crt(view_raw_crt), .native_cadence(view_native_cadence), .pixel_vblank(view_pixel_vblank), .plus_mode(view_plus_mode),
    .mode(view_mode), .scale(status[10:9]), .ar(status[26:25]),
    .integer_scale(status[29:28]), .mix(status[13:11]), .plus_display(status[58:56]),
    .r4(view_r4), .g4(view_g4), .b4(view_b4), .hs(view_hs), .vs(view_vs), .hbl(view_hbl), .vbl(view_vbl),
    .pixel_rate_select(status[30]), .forced_scandoubler(forced_scandoubler),
    .field_in(view_field), .vcrop_en(status[27]), .border_crop(status[50:49]),
    .HDMI_WIDTH(HDMI_WIDTH), .HDMI_HEIGHT(HDMI_HEIGHT),
    .HDMI_FREEZE(HDMI_FREEZE), .progress_pix(view_progress_pix), .gamma_bus(gamma_bus),
    .CE_PIXEL(CE_PIXEL), .VGA_R(irq_rgb[23:16]), .VGA_G(irq_rgb[15:8]), .VGA_B(irq_rgb[7:0]),
    .VGA_HS(VGA_HS), .VGA_VS(VGA_VS), .VGA_DE(VGA_DE), .VGA_SL(VGA_SL),
    .VIDEO_ARX(VIDEO_ARX), .VIDEO_ARY(VIDEO_ARY), .en270p(en270p),
    .obs_ce_pix(obs_ce_pix), .obs_r(obs_r), .obs_g(obs_g), .obs_b(obs_b),
    .obs_hs(obs_hs), .obs_vs(obs_vs), .obs_hbl(obs_hbl), .obs_vbl(obs_vbl),
    .obs_field(obs_field), .obs_native_cadence(obs_native_cadence),
    .obs_applied_config(obs_applied_config)
);

//////////////////////////////////////////////////////////////////////
// SSM marker detector (backlog B4, phase 1 of the CSL/SSM plan).
//
// Passive: it watches the opcode-fetch stream and the output-side sync, and
// drives nothing the machine can see. Off by default, in which case it is
// held in reset and issues no DDR3 traffic. The raster stamp uses the native
// 16 MHz output timebase, the same one the capture comparison will use.

wire ssm_enable = status[37];

wire [28:0] ssm_ddr_addr;
wire [63:0] ssm_ddr_din;
wire  [7:0] ssm_ddr_be, ssm_ddr_burstcnt;
wire        ssm_ddr_we, ssm_ddr_busy;

`ifdef SSM_S_PASSIVE_TRACE
`ifdef SSM_DT_PASSIVE_TRACE
wire [32:0] dt_video_observation={12'd0,dt_trace_state[0],ssm_sync_observation[3:2],
 snap_ga_intcnt,snap_ga_hcnt,
 (!hbl&&!vbl&&dt_trace_state[3]&&!(|{r4,g4,b4})),!(|{r4,g4,b4}),
 vbl,hbl,dt_trace_state[3],dt_trace_state[2],dt_trace_state[1]};
`endif
`endif
ssm_marker ssm
(
	.clk(clk_sys),
	.reset(reset),
	.enable(ssm_enable),

	.m1_fetch(ssm_m1_fetch),
	.bus_data(ssm_bus_data),
	.sync_observation(ssm_sync_observation),
`ifdef SSM_S_PASSIVE_TRACE
    .s_trace_enable(1'b1),
    .s_trace_addr(cpu_addr),
    // Same bank and byte address the SDRAM CPU port actually serves.
    .s_trace_qualified(!plus_mode && (classic_crtc_type == 2'd1) && !romen &&
        mem_bank==0 && ram_a=={7'd2,cpu_addr} &&
        !mf2_rom_en && !mf2_ram_en && !dan_ena && !sna_start &&
        !sna_busy && !save_hold && !ioctl_download),
    .s_trace_snapshot({
`ifdef SSM_DT_PASSIVE_TRACE
        dt_video_observation,
`else
        33'd0,
`endif
        snap_ppi_portb_in,
        snap_crtc_regs[79:72], snap_crtc_regs[71:64], snap_crtc_regs[63:56],
        snap_crtc_regs[47:40], snap_crtc_regs[39:32], snap_crtc_regs[7:0],
        snap_crtc_addr, snap_crtc_vsync_r, s_trace_crtc_state,
        snap_crtc_in_adj, snap_crtc_c5, snap_crtc_line, snap_crtc_row, snap_crtc_hcc}),
`endif

	.ce_pix(ce_16),
	.hsync(hs),
	.vsync(vs),
	.field(field),

	.last_code(),
	.event_count(),
	.dropped_count(),
	.event_stb(),

	.ddram_addr(ssm_ddr_addr),
	.ddram_din(ssm_ddr_din),
	.ddram_be(ssm_ddr_be),
	.ddram_burstcnt(ssm_ddr_burstcnt),
	.ddram_we(ssm_ddr_we),
	.ddram_busy(ssm_ddr_busy)
);

assign DDRAM_CLK = clk_sys;

//////////////////////////////////////////////////////////////////////
// OSD "Save snapshot" arms a request. The Z80 freezes at an instruction
// boundary while video timing continues. sna_save_capture associates the
// CPU state with the selected CRTC's character edge. The save stream
// reads RAM through the SDRAM cartridge port, publishes the image to
// DDR3 at 0x3E000000 and releases the CPU. scripts/hardware-loop/sna_pull.py
// retrieves the image over SSH.

reg old_save_osd = 1'b0;
always @(posedge clk_sys) old_save_osd <= status[38];
wire save_req = status[38] & ~old_save_osd;

// The Plus cartridge may finish a CPU fetch
// while held, but a cartridge download or an active legacy overlay excludes
// saving. Dandanator attachment is inert in Plus mode.
wire save_admit = !reset && !ioctl_download && !sna_busy && !sna_load &&
                  (!dan_eeprom_loaded || plus_mode) && !mf2_en && !cart_service_busy;

// Abort before a load or reset can change memory being dumped. Plus ASIC
// reset can precede CPU reset or occur during a ROM/Dandanator download.
wire save_abort = reset | sna_download | (plus_mode && plus_asic_reset);
wire save_ram128 = plus_mode ? plus_ram_128k : (model == 2'd0);
wire save_has_fdc = !plus_mode || plus_has_fdc;
// Imported snapshots can seed RAMmap even on a 64K model. The 64K Plus
// header describes the base map and the dump cannot cover expansion pages.
wire save_rampage_ok = (snap_mmu_rampage == 5'd3) &&
                        (!plus_mode || save_ram128 || (snap_mmu_rammap == 3'd0));

wire [8*135-1:0] save_hw_hdr;
wire [2047:0]    save_header;
wire [1036:0]    save_plus_state;
wire [4:0]       save_asic_word_index;
wire [63:0]      save_asic_word;
wire             save_captured, save_refused, save_cancelled, save_done;

sna_hw_header save_hw_header
(
	.ga_inksel(snap_ga_inksel),
	.ga_border(snap_ga_border),
	.ga_inkr(snap_ga_inkr),
	.ga_hromen(snap_ga_hromen),
	.ga_lromen(snap_ga_lromen),
	.ga_mode(snap_ga_mode),
	.ga_intcnt(snap_ga_intcnt),
	.ga_hcnt(snap_ga_hcnt),
	.ga_int_n(snap_ga_int_n),

	.mmu_rammap(snap_mmu_rammap),
	.mmu_rom_select_shadow(plus_mode ? snap_plus_romsel : snap_mmu_rom_select_shadow),

	.crtc_addr(snap_crtc_addr),
	.crtc_regs(snap_crtc_regs),
	.crtc_hcc(snap_crtc_hcc),
	.crtc_row(snap_crtc_row),
	.crtc_line(snap_crtc_line),
	.crtc_c5(snap_crtc_c5),
	.crtc_in_adj(snap_crtc_in_adj),
	.crtc_hsc(snap_crtc_hsc),
	.crtc_hsync(snap_crtc_hsync),
	.crtc_vsync_r(snap_crtc_vsync_r),
	.crtc_vsw_elapsed(snap_crtc_vsw_elapsed),

	.ppi_porta_in(snap_ppi_porta_in),
	.ppi_portb_in(snap_ppi_portb_in),
	.ppi_opc_r(snap_ppi_opc_r),
	.ppi_mode(snap_ppi_mode),

	.psg_addr(snap_psg_addr),
	.psg_regs(snap_psg_regs),

	.printer_data(snap_printer_data),
	.model(model),
	.plus_model(plus_model),
	.ram128(save_ram128),
	.crtc_type(classic_crtc_type),
	.fdc_motor(save_has_fdc && motor),
	.fdc_pcn_a(save_has_fdc ? snap_pcn_a : 8'd0),
	.fdc_pcn_b(save_has_fdc ? snap_pcn_b : 8'd0),

	.hdr(save_hw_hdr)
);

sna_save_capture save_capture
(
	.clk(clk_sys),
	.reset(save_abort),
	.save_req(save_req),
	.admit(save_admit),
	.snapshot_ready(!plus_mode || snap_dma_idle),
	.plus_mode(plus_mode),
	.plus_live({snap_asic, snap_plus_mapping}),
	.rampage_ok(save_rampage_ok),
	.release_req(save_done),
	.insn_start(cpu_insn_start),
	.halt_n(cpu_halt_n),
	.cpu_reg(cpu_reg),
	.hw_hdr(save_hw_hdr),
	.m1(m1),
	.char_edge(cclk_en_n),
	.ext(snap_ext),
	.hold(save_hold),
	.captured(save_captured),
	.refused(save_refused),
	.cancelled(save_cancelled),
	.busy(),
	.header(save_header),
	.plus_state(save_plus_state)
);

plus_sna_chunk_words save_chunk_words
(
	.plus_state(save_plus_state),
	.word_index(save_asic_word_index),
	.word_data(save_asic_word)
);

wire        save_ddr_request, save_ddr_grant, save_ddr_we, save_ddr_busy;
wire [28:0] save_ddr_addr;
wire [63:0] save_ddr_din;
wire  [7:0] save_ddr_be, save_ddr_burstcnt;

// The stream latches the running model's RAM bank and size on start.
sna_save_stream save_stream
(
	.clk(clk_sys),
	.reset(save_abort),
	.start(save_captured),
	.ram128(save_ram128),
	.plus_mode(plus_mode),
	.spr_rd(save_spr_rd),
	.spr_addr(save_spr_addr),
	.spr_rdata(save_spr_rdata),
	.asic_word_index(save_asic_word_index),
	.asic_word_data(save_asic_word),
	.bank(mem_bank),
	.header(save_header),
	.clkref(ce_ref),

	.cart_req(save_cart_req),
	.cart_bank(save_cart_bank),
	.cart_addr(save_cart_addr),
	.cart_dout(cart_mem_rdata),
	.cart_ack(save_cart_ack),

	.ddr_grant(save_ddr_grant),
	.ddr_request(save_ddr_request),
	.ddram_addr(save_ddr_addr),
	.ddram_din(save_ddr_din),
	.ddram_be(save_ddr_be),
	.ddram_burstcnt(save_ddr_burstcnt),
	.ddram_we(save_ddr_we),
	.ddram_busy(save_ddr_busy),

	.done(save_done),
	.active()
);

sna_cart_mux save_cart_mux
(
	.clk(clk_sys),
	.clkref(ce_ref),

	.a_req(cart_mem_req),
	.a_wr(cart_mem_write),
	.a_bank(cart_mem_bank),
	.a_addr(cart_mem_addr),
	.a_din(cart_mem_wdata),
	.a_ack(cart_mem_ack),
	.a_grant(cart_mem_grant),

	.b_req(save_cart_req),
	.b_bank(save_cart_bank),
	.b_addr(save_cart_addr),
	.b_ack(save_cart_ack),

	.cart_req(sdram_cart_req),
	.cart_wr(sdram_cart_wr),
	.cart_bank(sdram_cart_bank),
	.cart_addr(sdram_cart_addr),
	.cart_din(sdram_cart_din),
	.cart_ack(sdram_cart_ack),
	.cart_grant(sdram_cart_grant)
);

// The SSM marker keeps the DDR3 port by default; the save takes it only
// between SSM writes, and the marker sees busy while the save owns it.
sna_ddr_mux save_ddr_mux
(
	.clk(clk_sys),
	.reset(save_abort),

	.a_addr(ssm_ddr_addr),
	.a_din(ssm_ddr_din),
	.a_be(ssm_ddr_be),
	.a_burstcnt(ssm_ddr_burstcnt),
	.a_we(ssm_ddr_we),
	.a_busy(ssm_ddr_busy),

	.b_request(save_ddr_request),
	.b_grant(save_ddr_grant),
	.b_addr(save_ddr_addr),
	.b_din(save_ddr_din),
	.b_be(save_ddr_be),
	.b_burstcnt(save_ddr_burstcnt),
	.b_we(save_ddr_we),
	.b_busy(save_ddr_busy),

	.ddram_addr(DDRAM_ADDR),
	.ddram_din(DDRAM_DIN),
	.ddram_be(DDRAM_BE),
	.ddram_burstcnt(DDRAM_BURSTCNT),
	.ddram_we(DDRAM_WE),
	.ddram_busy(DDRAM_BUSY)
);

// OSD feedback, 1-based into the CONF_STR "I," entry: snapshot saved,
// refused, cancelled; cartridge refused (a refused CRO keeps the previous
// cartridge, a refused CPR leaves none), cartridge loaded with ROMs it
// cannot hold, or a classic ROM set loaded with ROMs it did not place;
// a CRO routed to the classic path on a Plus machine names that reason;
// a Plus model released from reset without a cartridge says so.
// CONF_STR text must not contain ';' or ','. hps_io latches `info` on the
// rising edge of `info_req`.
always @(posedge clk_sys) begin
	save_info_req <= 1'b0;
	if (save_done) begin
		save_info     <= 8'd1;
		save_info_req <= 1'b1;
	end
	else if (save_refused) begin
		save_info     <= 8'd2;
		save_info_req <= 1'b1;
	end
	else if (save_cancelled) begin
		save_info     <= 8'd3;
		save_info_req <= 1'b1;
	end
	else if (cart_load_refused) begin
		save_info     <= cart_load_refused_classic ? 8'd7 : 8'd4;
		save_info_req <= 1'b1;
	end
	else if (cart_load_commit && cart_load_skipped) begin
		save_info     <= 8'd5;
		save_info_req <= 1'b1;
	end
	else if (rom_set_skipped) begin
		save_info     <= 8'd6;
		save_info_req <= 1'b1;
	end
	else if (plus_no_cartridge) begin
		save_info     <= 8'd8;
		save_info_req <= 1'b1;
	end
	else if (board_refused) begin
		save_info     <= 8'd9;
		save_info_req <= 1'b1;
	end
end

//////////////////////////////////////////////////////////////////////

wire [7:0] audio_l, audio_r;

// CPC 6128 service schematic (CPU and tape/sound): PC5 drives cassette
// write data at the tape connector. The stereo jack and speaker take PSG audio.
// Both tape signals are a monitor that Tape sound enables. Software that
// toggles PC5 without saving, such as the Before the Flood music player,
// otherwise adds a loud 50 Hz buzz.
wire tape_write_monitor = tape_rec & status[20];
wire [8:0] audio_sys_l = audio_l + {tape_write_monitor, 1'b0, tape_play & status[20], 3'd0};
wire [8:0] audio_sys_r = audio_r + {tape_write_monitor, 1'b0, tape_play & status[20], 3'd0};

assign AUDIO_S   = 0;
assign AUDIO_MIX = status[8:7];
assign AUDIO_L   = {audio_sys_l + (playcity_ena ? playcity_audio_l : audio_sys_l), 7'd0};
assign AUDIO_R   = {audio_sys_r + (playcity_ena ? playcity_audio_r : audio_sys_r), 7'd0};

//////////////////////////////////////////////////////////////////////

wire tape_play = tape_ready ? tape_read : tape_adc;

wire tape_adc, tape_adc_act;
ltc2308_tape ltc2308_tape
(
	.clk(CLK_50M),
	.ADC_BUS(ADC_BUS),
	.dout(tape_adc),
	.active(tape_adc_act)
);

endmodule

// TEST BUILD ONLY: cold startup observer. No reset input to the recorder. Each clock
// samples the same pre-edge state as the integrated GA, including edge 0.
module cold_irq_observer (
    input clk, st0, reset, ready, rom, downloading, input [7:0] idx,
    input [1:0] model, input [15:0] ga,
    input m1, io_req, board_io, opcode, own,
    input [15:0] pc, input [7:0] data,
    input ce, de, vs, output reg paint = 0, output reg white = 0
);
    // One unconditionally clocked sink per live tap. All decisions below
    // use this stage only. No fanout from the observer back to the machine.
    (* preserve *) reg [59:0] samples;
    reg valid = 0;
    always @(posedge clk) begin
        samples <= {st0,reset,ready,rom,downloading,idx,model,ga,
                    m1,io_req,board_io,opcode,own,pc,data};
        valid <= 1;
    end
    wire s,r,sd,boot,dl,m,i,b,op,cart;
    wire [7:0] index_q,byte_q;
    wire [1:0] md;
    wire [15:0] addr;
    wire set_ack,held,ack,mrer,pending,fire,compat,cnt5,cn,pn;
    wire [5:0] count;
    assign {s,r,sd,boot,dl,index_q,md,set_ack,held,ack,mrer,pending,fire,
            compat,cnt5,cn,pn,count,m,i,b,op,cart,addr,byte_q} = samples;

    reg first = 0, second = 0, pre = 0, high_seen = 0, low_seen = 0;
    reg repeated = 0, cro = 0, frozen = 0;
    reg [15:0] initial_state = 0, assertion = 0, deassertion = 0, insertion = 0;
    reg [7:0] successor = 0;
    reg [23:0] run_ticks = 0;
    wire [15:0] state_q = {md,r,sd,pending,cnt5,held,ack,count,cn,pn};
    wire cpr = dl && index_q == 8'h08;
    wire [2:0] phase = {high_seen && !s, s, !high_seen && !s};
    wire fetch = op && !r;
    wire [13:0] events_q = {!r,boot,fetch,mrer,set_ack,held,ack,fire,compat,
                            pending,!cn,!pn,first && held,first && set_ack};
    reg [2:0] in_fetch = 0;
    wire [39:0] record [0:2];
    genvar k;
    generate for (k=0;k<3;k=k+1) begin : phase_history
        reg [13:0] sticky = 0;
        reg [24:0] bus_sample = 0;
        reg done = 0;
        always @(posedge clk) if (valid && !frozen) begin
            // Last qualified byte before the read falls. A reset or phase
            // change truncating a read cannot manufacture a completion.
            in_fetch[k] <= !cpr && phase[k] && fetch;
            if (!cpr && phase[k]) begin
                sticky <= sticky | events_q;
                if (!done && fetch) bus_sample <= {cart,addr,byte_q};
                if (in_fetch[k] && !op && !r) done <= 1;
            end
        end
        assign record[k] = {sticky,done,bus_sample};
    end endgenerate
    always @(posedge clk) if (valid && !frozen) begin
        if (!first) begin
            first <= 1;
            initial_state <= {s,r,sd,!m,!i,!b,set_ack,held,ack,mrer,
                              pending,fire,compat,cnt5,cn,pn};
        end else if (!second) begin
            second <= 1;
            successor <= {set_ack,held,ack,mrer,pending,cnt5,cn,pn};
        end
        if (cpr) begin
            insertion <= state_q;
            frozen <= 1;
        end else begin
            if (dl && index_q == 8'h48) cro <= 1;
            if (phase[0]) begin
                pre <= 1;
                if (!r && !(&run_ticks)) run_ticks <= run_ticks + 1'b1;
            end
            if (s && !high_seen) begin
                high_seen <= 1;
                assertion <= state_q;
            end
            if (phase[2] && !low_seen) begin
                low_seen <= 1;
                deassertion <= state_q;
            end
            if (s && low_seen) repeated <= 1;
        end
    end

    // CRC-16/CCITT-FALSE, MSB first over 28 frozen bytes. Serialize once.
    wire [223:0] payload = {first,second,pre,high_seen,low_seen,frozen,repeated,cro,
                            initial_state,successor,assertion,deassertion,insertion,
                            run_ticks,record[0],record[1],record[2]};
    reg [223:0] stream;
    reg [15:0] crc = 16'hffff;
    reg [7:0] bits_left = 0;
    reg started = 0;
    wire complete = started && bits_left == 0;
    always @(posedge clk) if (frozen) begin
        if (!started) begin
            started <= 1;
            stream <= payload;
            bits_left <= 224;
        end else if (!complete) begin
            crc <= {crc[14:0],1'b0} ^ ((crc[15]^stream[223]) ? 16'h1021 : 16'd0);
            stream <= {stream[222:0],1'b0};
            bits_left <= bits_left - 1'b1;
        end
    end
    wire [255:0] packet = {16'hd3a5,payload,crc};

    // Count final active pixels. Prepare a row well before x=32. The mixer
    // launches the next pixel on CE, so register ink one pixel ahead too.
    reg [9:0] x = 0, y = 0;
    reg was_de = 0;
    reg [15:0] row;
    wire [3:0] row_num = y[5:2] - 4'd4;
    always @(posedge clk) if (ce) begin
        was_de <= de;
        if (vs) y <= 0;
        else if (!de && was_de && !(&y)) y <= y + 1'b1;
        if (!de) x <= 0;
        else if (!(&x)) x <= x + 1'b1;
        if (x == 10'd8) row <= packet[255-16*row_num -: 16];
        paint <= complete && de && x >= 31 && x < 159 && y >= 16 && y < 80;
        if (x[2:0] == 7 && x >= 31) begin
            white <= row[15];
            row <= {row[14:0],1'b0};
        end
    end
endmodule
