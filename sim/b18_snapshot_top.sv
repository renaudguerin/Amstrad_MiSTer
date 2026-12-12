// Shared B18 save/reload fixture. All owners and payload decoders are
// production RTL; C++ supplies byte-addressed RAM and the DDR write sink.
// FDC is intentionally absent: motor and physical tracks are fixed at zero.
// Video defaults to zero; VIDEO_RAM enables the external word backend for
// the real motherboard byte-to-RGB boundary regression.
// PLUS_SAVE enables the cartridge service and uncompressed CPC+ restore.
module b18_snapshot_top #(
    parameter PLUS_MODE = 1'b0,
    parameter VIDEO_RAM = 1'b0,
    parameter PLUS_SAVE = 1'b0
) (
    input clk, reset_btn,
    input pause,
    input [1:0] filter_request,
    input [1:0] model,
    input [1:0] crtc_type,
    input save_req, sna_download, load_wr,
    input [24:0] load_addr,
    input [7:0] load_data, mem_din, cart_dout,
    input cart_ack, ddram_busy,
    output [22:0] mem_addr,
    output [1:0] mem_bank,
    output mem_rd, mem_wr,
    output [7:0] mem_dout,
    output load_mem_wr,
    output [22:0] load_mem_addr,
    output [1:0] load_mem_bank,
    output cart_req,
    output [22:0] cart_addr,
    output [1:0] cart_bank,
    output [28:0] ddram_addr,
    output [63:0] ddram_din,
    output ddram_we, captured, save_hold, save_done, sna_start, sna_load, sna_hold,
    output reg owner_reset = 1'b0,
    output [211:0] cpu_reg,
    output [15:0] cpu_addr,
    output cpu_insn_start, cpu_halt_n,
    output [1079:0] hw_header,
    output [2047:0] saved_header,
    output reg [1:0] active_model = 2'd0,
    output cpu_iorq, cpu_mreq, cpu_rd, cpu_wr,
    output [7:0] ppi_a_latch, ppi_b_latch,
    // Passive counter observations for the Plus production-CPU boundary test.
    output [7:0] plus_hcc, plus_r0,
    output [6:0] plus_row,
    output [4:0] plus_raster,
    output plus_cclk,
    // External memory backend and passive video observations. Defaults leave
    // existing classic/save and R0 callers at their original zero-pixel input.
    input [15:0] video_word,
    output [14:0] video_addr,
    output [11:0] video_rgb,
    output [4:0] video_pen,
    output video_hs, video_vs, video_de,
    // Passive classic CRTC/GA observations for the CRTC2 mode-split test.
    output [7:0] classic_hcc,
    output ga_mode_sync,
    output [1:0] ga_colour_mode,
    // GA40010 FORCE_BLANK as sampled on cen_16, the first RGB blank stage.
    output ga_blank_sample,
    // The external held-request SDRAM backend serves both save and cartridge.
    input cart_load, cart_grant,
    output cart_wr, cart_load_ready, cart_service_busy, cart_owned,
    output [7:0] cart_wdata,
    output sna_wait, snap_dma_idle,
    // Passive per-clock state for the SNA round-trip bench: CPU bus,
    // selected CRTC counters and pins, Gate Array sync counters, video.
    output [63:0] obs_cpu, obs_crtc, obs_ga, obs_video
);
    // Production 64 MHz divider; neither phase is reset by a snapshot.
    reg [2:0] div = 3'd0;
    reg ce_16 = 1'b0, ce_ref = 1'b0;
    always @(posedge clk) begin
        div <= div + 1'd1;
        ce_ref <= !div;
        ce_16 <= !div[1:0];
    end

    wire owner_reset_hold;
    wire sna_v3, sna_busy, sna_busy_registered, sna_load_armed;
    wire [1:0] sna_hdr_model;
    wire [1:0] active_crtc;
    wire sna_admitted, sna_unavailable;

    // Keep the fixture's original 0/1 type numbering. The selector takes
    // the MiSTer menu values (0=Type 1, 1=Type 0).
    classic_crtc_select crtc_selector (
        .clk(clk), .reset_apply(reset_btn),
        .requested({crtc_type[1], crtc_type[0] ^ !crtc_type[1]}),
        .plus_mode(PLUS_MODE),
        .sna_download_request(sna_download), .sna_hold(sna_busy),
        .sna_hold_registered(sna_busy_registered),
        .crtc_type(active_crtc), .applied_request(),
        .sna_unavailable(sna_unavailable),
        .sna_download(sna_admitted)
    );
    always @(posedge clk) begin
        owner_reset <= reset_btn | owner_reset_hold;
        if (sna_start) active_model <= sna_hdr_model;
        else if (owner_reset) active_model <= model;
    end
    assign mem_bank = PLUS_SAVE ? 2'd0 : (sna_start ? sna_hdr_model : active_model);
    wire plus_ram128, plus_has_fdc, plus_has_tape;
    plus_model_select capabilities (
        .plus_model(PLUS_SAVE ? model : 2'd0),
        .plus_mode(), .ram_128k(plus_ram128), .has_fdc(plus_has_fdc), .has_tape(plus_has_tape)
    );
    wire save_ram128 = PLUS_SAVE ? plus_ram128 : (active_model == 2'd0);
    wire spr_rd;
    wire [10:0] spr_addr;
    wire [7:0] spr_rdata;
    wire [1023:0] snap_asic;
    wire [12:0] snap_plus_mapping;
    wire [7:0] snap_plus_romsel;
    wire [1036:0] saved_plus_state;
    wire [4:0] asic_word_index;
    wire [63:0] asic_word;
    wire save_cart_req, save_cart_ack;
    wire [1:0] save_cart_bank;
    wire [22:0] save_cart_addr;
    wire plus_unlocked, plus_aspage_on, plus_cart_stall;
    wire asic_iorq, romen;
    wire plus_asic_rd, plus_vec_valid;
    wire [7:0] plus_asic_dout, plus_vec_byte, plus_io_bus_byte, plus_cart_dout;
    wire mb_mem_rd, mb_mem_wr;
    wire [11:0] board_rgb;
    assign mem_rd = !owner_reset && mb_mem_rd;
    assign mem_wr = !owner_reset && mb_mem_wr &&
                    !(PLUS_SAVE && plus_aspage_on && cpu_addr[15:14] == 2'b01);
    wire [7:0] ram_din = mem_rd ? mem_din : 8'hff;
    wire [7:0] cpu_din = !PLUS_SAVE ? ram_din :
                         plus_vec_valid ? plus_vec_byte :
                         plus_asic_rd ? plus_asic_dout :
                         cart_owned ? plus_cart_dout : ram_din;
    assign ppi_a_latch = motherboard.PPI.opa_r;
    assign ppi_b_latch = motherboard.PPI.opb_r;

    // Standard uncompressed SNA data region, matching Amstrad.sv.
    // The C++ RAM retires each accepted byte on this edge, so no physical
    // SDRAM queue/drain remains outstanding beyond load_mem_wr.
    wire [15:0] sna_mem_size;
    wire [15:0] std_mem_size = sna_mem_size > 16'd128 ? 16'd128 : sna_mem_size;
    wire [24:0] payload_addr = load_addr - 25'h100;
    wire [24:0] chunk_start = 25'h100 + {std_mem_size[14:0], 10'd0};
    assign load_mem_wr = sna_admitted && load_wr && load_addr >= 25'h100 &&
                         load_addr < chunk_start && {9'd0, payload_addr[16:10]} < std_mem_size;
    assign load_mem_addr = {9'd8 + {6'd0, payload_addr[16:14]}, payload_addr[13:0]};
    assign load_mem_bank = sna_hdr_model;
    wire header_wr = sna_admitted && load_wr && load_addr < 25'h100;
    wire [211:0] sna_cpu_dir;
    wire [4:0] sna_crtc_addr;
    wire [143:0] sna_crtc_regs;
    wire [4:0] sna_ga_inksel;
    wire [135:0] sna_ga_palette;
    wire [7:0] sna_ga_config;
    wire [7:0] sna_ram_config;
    wire [7:0] sna_rom_select;
    wire [7:0] sna_ppi_a;
    wire [7:0] sna_ppi_b;
    wire [7:0] sna_ppi_c;
    wire [7:0] sna_ppi_control;
    wire [3:0] sna_psg_addr;
    wire [127:0] sna_psg_regs;
    wire  sna_hsync;
    wire [7:0] sna_crtc_hcc;
    wire [6:0] sna_crtc_line;
    wire [4:0] sna_crtc_raster;
    wire [4:0] sna_crtc_vta;
    wire [3:0] sna_crtc_hsw;
    wire [3:0] sna_crtc_vsw;
    wire  sna_crtc_vs;
    wire  sna_crtc_adj;
    wire [1:0] sna_ga_vsdelay;
    wire [5:0] sna_ga_intcnt;
    wire  sna_int_pending;
    wire [4:0] snap_ga_inksel;
    wire [4:0] snap_ga_border;
    wire [79:0] snap_ga_inkr;
    wire  snap_ga_hromen;
    wire  snap_ga_lromen;
    wire [1:0] snap_ga_mode;
    wire [5:0] snap_ga_intcnt;
    wire [4:0] snap_ga_hcnt;
    wire  snap_ga_int_n;
    wire [4:0] snap_crtc_addr;
    wire [143:0] snap_crtc_regs;
    wire [7:0] snap_crtc_hcc;
    wire [6:0] snap_crtc_row;
    wire [4:0] snap_crtc_line;
    wire [4:0] snap_crtc_c5;
    wire  snap_crtc_in_adj;
    wire [3:0] snap_crtc_hsc;
    wire  snap_crtc_hsync;
    wire  snap_crtc_vsync_r;
    wire [3:0] snap_crtc_vsw_elapsed;
    wire [2:0] snap_mmu_rammap;
    wire [4:0] snap_mmu_rampage;
    wire [7:0] snap_mmu_rom_select_shadow;
    wire [7:0] snap_ppi_porta_in;
    wire [7:0] snap_ppi_portb_in;
    wire [7:0] snap_ppi_opc_r;
    wire [7:0] snap_ppi_mode;
    wire [7:0] snap_psg_addr;
    wire [127:0] snap_psg_regs;
    wire [7:0] snap_printer_data;

wire         sna_ext_valid;
wire   [5:0] sna_lead;
wire [335:0] sna_ext;
wire [335:0] snap_ext;

plus_sna_header sna_header
(
	.clk(clk),
	.sna_download(sna_admitted),
	.wr(header_wr),
	.addr(load_addr[7:0]),
	.data(load_data),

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

sna_cpu_header sna_cpu_header
(
	.clk(clk),
	.sna_download(sna_admitted),
	.wr(header_wr),
	.addr(load_addr[7:0]),
	.data(load_data),
	.menu_model(model),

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

    wire plus_sna_busy, plus_sna_active, plus_sna_wr, plus_sna_unlock;
    wire [13:0] plus_sna_addr;
    wire [7:0] plus_sna_data, plus_sna_rmr2;
    wire [4:0] plus_sna_seq_state;
    wire [35:0] sna_loop_cnt, sna_pause_cnt;
    wire [47:0] sna_loop_addr;
    wire [23:0] sna_pause_presc;
    reg sna_admitted_d = 1'b0;
    always @(posedge clk) sna_admitted_d <= sna_admitted;
    wire plus_asic_reset = PLUS_SAVE && (reset_btn || (sna_admitted && !sna_admitted_d));

    if (PLUS_SAVE) begin : plus_io
        // Test transport exposes only the uncompressed CPC+ path. Deliver
        // accepted bytes through the same one-clock staging as Amstrad.sv.
        reg [31:0] tag, chunk_size;
        reg chunk_start_pulse = 1'b0, chunk_wr = 1'b0;
        reg [7:0] chunk_data;
        wire [24:0] chunk_offset = load_addr - chunk_start;
        always @(posedge clk) begin
            chunk_start_pulse <= 1'b0;
            chunk_wr <= 1'b0;
            if (sna_admitted && load_wr && load_addr >= chunk_start) begin
                if (chunk_offset < 25'd4)
                    tag <= {tag[23:0], load_data};
                else if (chunk_offset < 25'd8) begin
                    chunk_size <= {load_data, chunk_size[31:8]};
                    if (chunk_offset == 25'd7 && tag == "CPC+")
                        chunk_start_pulse <= 1'b1;
                end else if (tag == "CPC+" && {7'd0, chunk_offset} - 32'd8 < chunk_size) begin
                    chunk_wr <= 1'b1;
                    chunk_data <= load_data;
                end
            end
        end

        plus_sna_parser parser (
            .clk(clk), .reset(reset_btn), .sna_download(sna_admitted),
            .cpc_plus_chunk_start(chunk_start_pulse),
            .cpc_plus_byte_wr(chunk_wr), .cpc_plus_byte_data(chunk_data),
            .ioctl_wait(sna_wait), .busy(plus_sna_busy),
            .asic_sna_active(plus_sna_active),
            .asic_sna_wr(plus_sna_wr), .asic_sna_addr(plus_sna_addr),
            .asic_sna_data(plus_sna_data), .asic_sna_rmr2(plus_sna_rmr2),
            .asic_sna_unlock(plus_sna_unlock), .asic_sna_seq_state(plus_sna_seq_state),
            .asic_sna_loop_cnt0(sna_loop_cnt[0+:12]), .asic_sna_loop_cnt1(sna_loop_cnt[12+:12]),
            .asic_sna_loop_cnt2(sna_loop_cnt[24+:12]), .asic_sna_loop_addr0(sna_loop_addr[0+:16]),
            .asic_sna_loop_addr1(sna_loop_addr[16+:16]), .asic_sna_loop_addr2(sna_loop_addr[32+:16]),
            .asic_sna_pause_cnt0(sna_pause_cnt[0+:12]), .asic_sna_pause_cnt1(sna_pause_cnt[12+:12]),
            .asic_sna_pause_cnt2(sna_pause_cnt[24+:12]), .asic_sna_pause_presc0(sna_pause_presc[0+:8]),
            .asic_sna_pause_presc1(sna_pause_presc[8+:8]), .asic_sna_pause_presc2(sna_pause_presc[16+:8])
        );

        wire valid, ready, granted;
        wire [4:0] page;
        wire [13:0] offset;
        wire [7:0] data;
        plus_mmu mapping (
            .clk(clk), .reset(owner_reset), .plus_mode(PLUS_MODE), .gx4000(model == 2'd1),
            .io_rd(cpu_rd && asic_iorq), .io_wr(cpu_wr && asic_iorq),
            .mem_rd(mem_rd), .A(cpu_addr),
            .D((cpu_rd && asic_iorq) ? plus_io_bus_byte : mem_dout), .rom_en(romen), .exp_n(1'b0),
            .cart_valid(valid), .cart_page(page), .cart_offset(offset),
            .cart_ready(ready), .cart_granted(granted), .cart_data(data), .cart_busy(cart_service_busy),
            .cart_own(cart_owned), .cart_stall(plus_cart_stall), .cart_dout(plus_cart_dout),
            .asic_page_on(plus_aspage_on), .asic_unlocked(plus_unlocked),
            .sna_load(sna_start), .sna_rmr2(plus_sna_rmr2), .sna_unlock(plus_sna_unlock),
            .sna_ga_config(sna_ga_config), .sna_romsel(sna_rom_select),
            .sna_seq_state(plus_sna_seq_state), .snap_romsel(snap_plus_romsel),
            .snap_mapping(snap_plus_mapping)
        );

        reg cart_load_d = 1'b0;
        always @(posedge clk) cart_load_d <= cart_load;
        wire a_req, a_wr, a_ack, a_grant;
        wire [1:0] a_bank;
        wire [22:0] a_addr;
        wire [7:0] a_data;
        plus_cartridge_memory #(.CLEAR_BYTES(20'd1)) cartridge (
            .clk(clk), .cold_reset(1'b0), .detach(1'b0),
            .load_begin(cart_load && !cart_load_d), .load_preserve(1'b0),
            .load_group_count(4'd0), .load_group_numbers(256'd0), .load_group_masks(152'd0),
            .load_commit(!cart_load && cart_load_d), .load_abort(1'b0),
            .load_valid(cart_load && load_wr), .load_page(load_addr[19:14]),
            .load_offset({1'b0, load_addr[13:0]}), .load_data(load_data),
            .load_ready(cart_load_ready), .load_error(), .load_published(),
            .cpu_valid(valid), .cpu_page(page), .cpu_offset(offset),
            .cpu_ready(ready), .cpu_granted(granted), .cpu_data(data),
            .image_valid(), .busy(cart_service_busy), .mem_req(a_req),
            .mem_write(a_wr), .mem_bank(a_bank), .mem_addr(a_addr), .mem_wdata(a_data),
            .mem_ack(a_ack), .mem_grant(a_grant), .mem_rdata(cart_dout)
        );

        sna_cart_mux port_owner (
            .clk(clk), .clkref(ce_ref), .a_req(a_req), .a_wr(a_wr), .a_bank(a_bank),
            .a_addr(a_addr), .a_din(a_data), .a_ack(a_ack), .a_grant(a_grant),
            .b_req(save_cart_req), .b_bank(save_cart_bank), .b_addr(save_cart_addr),
            .b_ack(save_cart_ack), .cart_req(cart_req), .cart_wr(cart_wr),
            .cart_bank(cart_bank), .cart_addr(cart_addr), .cart_din(cart_wdata),
            .cart_ack(cart_ack), .cart_grant(cart_grant)
        );

        plus_sna_chunk_words words (
            .plus_state(saved_plus_state), .word_index(asic_word_index), .word_data(asic_word)
        );
    end else begin : no_plus_io
        assign {plus_unlocked, plus_aspage_on, cart_owned, plus_cart_stall, plus_cart_dout} = '0;
        assign {snap_plus_mapping, snap_plus_romsel, asic_word} = '0;
        assign {cart_wr, cart_load_ready, cart_service_busy, cart_wdata, sna_wait} = '0;
        assign {plus_sna_busy, plus_sna_active, plus_sna_wr, plus_sna_unlock} = '0;
        assign {plus_sna_addr, plus_sna_data, plus_sna_rmr2, plus_sna_seq_state} = '0;
        assign {sna_loop_cnt, sna_pause_cnt, sna_loop_addr, sna_pause_presc} = '0;
        assign {cart_req, cart_bank, cart_addr} = {save_cart_req, save_cart_bank, save_cart_addr};
        assign save_cart_ack = cart_ack;
    end

    sna_apply apply_controller (
        .clk(clk), .sna_download(sna_admitted), .romdl_wait(1'b0),
        .boot_wr(load_mem_wr), .sna_rle_pending(1'b0), .sna_abort(1'b0), .plus_sna_busy(plus_sna_busy),
        .phase_ready(plus_cclk), .lead(sna_lead),
        .finish_pending(), .apply_cnt(), .sna_start(sna_start), .sna_load(sna_load),
        .sna_load_armed(sna_load_armed), .sna_hold(sna_hold), .sna_busy(sna_busy),
        .sna_busy_registered(sna_busy_registered),
        .owner_reset_hold(owner_reset_hold)
    );

    Amstrad_motherboard motherboard (
        .reset(owner_reset),
        .clk(clk),
        .ce_16(ce_16),
        .plus_mode(PLUS_MODE),
        .plus_unlocked(plus_unlocked),
        .plus_ram_128k(plus_ram128),
        .plus_has_fdc(plus_has_fdc),
        .plus_has_tape(plus_has_tape),
        .plus_mem_wait(plus_cart_stall),
        .plus_aspage_on(plus_aspage_on),
        .plus_asic_dout(plus_asic_dout),
        .plus_asic_rd(plus_asic_rd),
        .plus_vec_byte(plus_vec_byte),
        .plus_vec_valid(plus_vec_valid),
        .joy1(7'b0000001),
        .joy2('0),
        .right_shift_mod('0),
        .keypad_mod('0),
        .ps2_key('0),
        .joy1_sel(),
        .joy2_sel(),
        .key_nmi(),
        .key_reset(),
        .Fn(),
        .ppi_jumpers(4'b1010),
        .crtc_type(active_crtc),
        .sync_filter(filter_request),
        .no_wait('0),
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
        .sna_hold(sna_hold | pause),
        .save_hold(save_hold),
        .snap_spr_rd(spr_rd), .snap_spr_addr(spr_addr), .snap_spr_rdata(spr_rdata),
        .snap_dma_idle(snap_dma_idle), .snap_asic(snap_asic),
        .sna_hsync(sna_hsync),
        .sna_dma_loop_cnt0(sna_loop_cnt[0+:12]),
        .sna_dma_loop_cnt1(sna_loop_cnt[12+:12]),
        .sna_dma_loop_cnt2(sna_loop_cnt[24+:12]),
        .sna_dma_loop_addr0(sna_loop_addr[0+:16]),
        .sna_dma_loop_addr1(sna_loop_addr[16+:16]),
        .sna_dma_loop_addr2(sna_loop_addr[32+:16]),
        .sna_dma_pause_cnt0(sna_pause_cnt[0+:12]),
        .sna_dma_pause_cnt1(sna_pause_cnt[12+:12]),
        .sna_dma_pause_cnt2(sna_pause_cnt[24+:12]),
        .sna_dma_pause_presc0(sna_pause_presc[0+:8]),
        .sna_dma_pause_presc1(sna_pause_presc[8+:8]),
        .sna_dma_pause_presc2(sna_pause_presc[16+:8]),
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
        .sna_ext_valid(sna_ext_valid), .sna_ext(sna_ext), .snap_ext(snap_ext),
        .sna_plus_chunk(plus_sna_active),
        .plus_sna_wr(plus_sna_wr),
        .plus_sna_addr(plus_sna_addr),
        .plus_sna_data(plus_sna_data),
        .plus_asic_reset(plus_asic_reset),
        .tape_in(1'b1),
        .tape_out(),
        .tape_motor(),
        .audio_l(),
        .audio_r(),
        .mode(),
        .full_phase_valid(), .full_phase_rgb(),
        .red(board_rgb[11:8]),
        .green(board_rgb[7:4]),
        .blue(board_rgb[3:0]),
        .ssm_m1_fetch(),
        .ssm_bus_data(),
        .ssm_sync_observation(),
        .hblank(),
        .vblank(),
        .hsync(),
        .vsync(),
        .field(),
        .frame_field(),
        .raw_crt(),
        .pixel_vblank(),
        .native_cadence(),
        .vram_din(VIDEO_RAM ? video_word : 16'd0),
        .vram_addr(video_addr),
        .vram_ready(1'b1),
        .rom_lookup(), .rom_slot(), .rom_present(1'b0),
        .ram64k(!save_ram128),
        .mem_addr(mem_addr),
        .mem_rd(mb_mem_rd),
        .mem_wr(mb_mem_wr),
        .romen(romen),
        .phi_n(),
        .phi_en_n(),
        .phi_en_p(), .cclk_en_n(plus_cclk),
        .cpu_addr(cpu_addr),
        .cpu_dout(mem_dout),
        .cpu_din(cpu_din),
        .iorq(cpu_iorq),
        .asic_iorq(asic_iorq),
        .mreq(cpu_mreq),
        .rd(cpu_rd),
        .wr(cpu_wr),
        .m1(),
        .io_bus_byte(plus_io_bus_byte),
        .ga_ready(),
        .irq(1'b0),
        .nmi(1'b0),
        .cursor(),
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
	.mmu_rom_select_shadow(PLUS_SAVE ? snap_plus_romsel : snap_mmu_rom_select_shadow),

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
	.model(active_model),
	.plus_model(PLUS_SAVE ? model : 2'd0),
	.ram128(save_ram128),
	.crtc_type(PLUS_SAVE ? 3'd3 : {1'b0, active_crtc}),
	.fdc_motor(1'b0),
	.fdc_pcn_a(8'd0),
	.fdc_pcn_b(8'd0),

	.hdr(hw_header)
);

    assign plus_hcc = PLUS_MODE ? motherboard.asic_vid.hcc : 8'd0;
    // R0 write observer at the start of the strobe. The terminal normally
    // compares against R0_h_total, which stores at the end of the strobe.
    assign plus_r0 = PLUS_MODE ? motherboard.asic_vid.r0_live : 8'd0;
    assign plus_row = PLUS_MODE ? motherboard.asic_vid.charline : 7'd0;
    assign plus_raster = PLUS_MODE ? motherboard.asic_vid.raster : 5'd0;

    // CRTC2 observes the discrete GA pins. CRTC4 checks the active
    // board-level RGB and its selected CRTC sync and display pins.
    wire observe_crtc4 = !PLUS_MODE && (active_crtc == 2'd3);
    assign video_rgb = observe_crtc4 ? board_rgb :
                       !PLUS_MODE ? {6'd0, motherboard.ga_red, motherboard.ga_green, motherboard.ga_blue} :
                       {motherboard.plus_rgb_r, motherboard.plus_rgb_g, motherboard.plus_rgb_b};
    assign video_pen = motherboard.asic_vid.PEN;
    assign video_hs = observe_crtc4 ? motherboard.hs_sel :
                      !PLUS_MODE ? motherboard.GateArray.HSYNC_I : motherboard.plus_crtc_hs;
    assign video_vs = observe_crtc4 ? motherboard.vs_sel :
                      !PLUS_MODE ? motherboard.GateArray.VSYNC_I : motherboard.plus_crtc_vs;
    assign video_de = observe_crtc4 ? motherboard.de_sel :
                      !PLUS_MODE ? motherboard.GateArray.DISPEN : motherboard.asic_vid.eff_de;

    assign classic_hcc = active_crtc == 2'd2 ? motherboard.crtc2.hcc : motherboard.crtc.hcc;

    // Round-trip observations. Integrated timing covers Plus and classic CRTC4.
    wire obs_integrated = PLUS_MODE || active_crtc == 2'd3;
    wire obs_asic4 = !PLUS_MODE && active_crtc == 2'd3;
    assign obs_cpu = {32'd0, motherboard.INT_n, cpu_halt_n, motherboard.RFSH_n,
                      motherboard.M1_n, motherboard.MREQ_n, motherboard.IORQ_n,
                      motherboard.RD_n, motherboard.WR_n, motherboard.D, motherboard.A};
    wire [7:0] obs_hcc = PLUS_MODE ? motherboard.asic_vid.hcc :
                         obs_asic4 ? motherboard.crtc4_vid.hcc :
                         active_crtc == 2'd2 ? motherboard.crtc2.hcc : motherboard.crtc.hcc;
    wire [6:0] obs_row = PLUS_MODE ? motherboard.asic_vid.charline :
                         obs_asic4 ? motherboard.crtc4_vid.charline :
                         active_crtc == 2'd2 ? motherboard.crtc2.row : motherboard.crtc.row;
    wire [4:0] obs_line = PLUS_MODE ? motherboard.asic_vid.raster :
                          obs_asic4 ? motherboard.crtc4_vid.raster :
                          active_crtc == 2'd2 ? motherboard.crtc2.raster : motherboard.crtc.line;
    wire obs_adj = PLUS_MODE ? motherboard.asic_vid.in_adj :
                   obs_asic4 ? motherboard.crtc4_vid.in_adj :
                   active_crtc == 2'd2 ? motherboard.crtc2.in_adjustment : motherboard.crtc.in_adj;
    assign obs_crtc = {21'd0, motherboard.ra_sel, motherboard.ma_sel,
                       motherboard.de_sel, motherboard.vs_sel, motherboard.hs_sel,
                       obs_adj, obs_line, obs_row, obs_hcc};
    wire [4:0] obs_hcnt = obs_integrated ? motherboard.asic_ga.hcnt_reg :
                          motherboard.GateArray.syncgen_sync.hcnt_reg;
    wire [5:0] obs_intcnt = obs_integrated ? motherboard.asic_ga.intcnt_reg :
                            motherboard.GateArray.syncgen_sync.intcnt_reg;
    wire obs_ga_int = obs_integrated ? motherboard.plus_ga_int_n : motherboard.ga_int_n;
    wire obs_ga_hs = obs_integrated ? motherboard.plus_hsync_o : motherboard.ga_hsync_o;
    wire obs_ga_vs = obs_integrated ? motherboard.plus_vsync_o : motherboard.ga_vsync_o;
    wire obs_ga_vbl = obs_integrated ? motherboard.plus_vblank : motherboard.ga_vblank_o;
    assign obs_ga = {47'd0, motherboard.cclk_en_n, motherboard.phi_en_p, obs_ga_vbl,
                     obs_ga_vs, obs_ga_hs, obs_ga_int, obs_intcnt, obs_hcnt};
    assign obs_video = {49'd0, video_de, video_vs, video_hs, video_rgb};
    assign ga_mode_sync = motherboard.GateArray.mode_sync_en;
    assign ga_colour_mode = motherboard.GateArray.video_sync.colour_mode;
    assign ga_blank_sample = motherboard.GateArray.video_sync.blank_stage1;

    wire [2047:0] save_header;
    assign saved_header = save_header;
    wire save_abort = owner_reset | sna_admitted | plus_asic_reset;
    sna_save_capture capture (
        .clk(clk), .reset(save_abort), .save_req(save_req),
        .admit(!owner_reset && !sna_download && !sna_busy && !sna_load &&
               !sna_unavailable && !cart_service_busy),
        .snapshot_ready(!PLUS_SAVE || snap_dma_idle),
        .plus_mode(PLUS_SAVE), .plus_live({snap_asic, snap_plus_mapping}),
        .plus_state(saved_plus_state),
        .rampage_ok((snap_mmu_rampage == 5'd3) &&
                    (!PLUS_SAVE || save_ram128 || (snap_mmu_rammap == 3'd0))),
        .release_req(save_done),
        .insn_start(cpu_insn_start), .halt_n(cpu_halt_n),
        .cpu_reg(cpu_reg), .hw_hdr(hw_header), .hold(save_hold),
        .m1(!motherboard.M1_n), .char_edge(plus_cclk), .ext(snap_ext),
        .captured(captured), .refused(), .cancelled(), .busy(), .header(save_header)
    );
    // This fixture is the sole DDR master. The physical SDRAM and DDR mux
    // have independent production-boundary benches.
    wire ddr_request;
    sna_save_stream stream (
        .clk(clk), .reset(save_abort), .start(captured),
        .ram128(save_ram128), .bank(mem_bank), .header(save_header),
        .plus_mode(PLUS_SAVE), .spr_rd(spr_rd), .spr_addr(spr_addr), .spr_rdata(spr_rdata),
        .asic_word_index(asic_word_index), .asic_word_data(asic_word),
        .clkref(ce_ref), .cart_req(save_cart_req), .cart_bank(save_cart_bank),
        .cart_addr(save_cart_addr), .cart_dout(cart_dout), .cart_ack(save_cart_ack),
        .ddr_grant(ddr_request), .ddr_request(ddr_request),
        .ddram_addr(ddram_addr), .ddram_din(ddram_din), .ddram_be(),
        .ddram_burstcnt(), .ddram_we(ddram_we), .ddram_busy(ddram_busy),
        .done(save_done), .active()
    );
endmodule
