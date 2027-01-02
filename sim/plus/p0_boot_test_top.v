`timescale 1ns/1ps

// P0 boot integration: the production CPR/CRO/XPR loader feeds the production
// cartridge memory service on a real SDRAM controller. The C++ model
// observes physical SDRAM commands and supplies CAS-latency read data,
// exactly like sdram_cartridge_test_top.
module p0_boot_test_top
(
	input             clk,
	input             clkref,
	input             init,

	input             reset,

	input             ioctl_download,
	input      [7:0]  ioctl_index,
	input             ioctl_wr,
	input      [26:0] ioctl_addr,
	input      [7:0]  ioctl_dout,
	output            ioctl_wait,

	input       [1:0] menu_plus_model,
	input       [8:0] classic_read_page,
	output      [8:0] classic_mapped_page,
	output      [1:0] plus_model,
	output      [1:0] requested_plus_model,
	output            model_request,
	output            cartridge_refused,
	output            cartridge_refused_classic,
	output            rom_set_skipped,

	input             cpu_valid,
	input      [4:0]  cpu_page,
	input      [13:0] cpu_offset,
	output            cpu_ready,
	output      [7:0] cpu_data,

	input             use_mmu,
	input             mmu_mem_rd,
	input      [15:0] mmu_A,
	output            mmu_cart_own,
	output            mmu_cart_stall,
	output      [7:0] mmu_cart_dout,

	output            image_valid,
	output            extended_block,
	output            load_published,
	output            service_busy,

	input      [15:0] memory_dq,
	input             memory_dq_oe,
	output     [15:0] observed_dq,
	output     [12:0] sdram_a,
	output      [1:0] sdram_ba,
	output            sdram_dqml,
	output            sdram_dqmh,
	output            sdram_nwe,
	output            sdram_nras,
	output            sdram_ncas,
	output            debug_ready,
	output      [2:0] debug_q
);

wire        load_begin, load_preserve, load_commit, load_abort;
wire        load_valid, load_ready;
wire        cart_wait;
wire        set_active, set_write, set_commit, set_skipped;
wire  [4:0] set_slot;
wire [17:0] set_mask;
wire classic_mode = plus_model == 2'd0;
wire boot_done;
wire  [8:0] load_page;
wire [13:0] load_offset;
wire  [7:0] load_data;

wire        mem_req, mem_write, mem_ack, mem_grant;
wire  [1:0] mem_bank;
wire [22:0] mem_addr;
wire  [7:0] mem_wdata, mem_rdata;

wire [15:0] sdram_dq;
wire        unused_sdram_clk, unused_sdram_cke, unused_sdram_ncs;
wire  [7:0] unused_dout;
wire [15:0] unused_vram_dout;
wire  [7:0] unused_tape_dout;
wire        unused_tape_wr_ack, unused_tape_rd_ack;

wire        mmu_cart_valid, mmu_cart_ready, mmu_cart_granted;
wire  [4:0] mmu_cart_page;
wire [13:0] mmu_cart_offset;
wire  [7:0] mmu_cart_data;
wire        service_cpu_valid = use_mmu ? mmu_cart_valid : cpu_valid;
wire  [4:0] service_cpu_page = use_mmu ? mmu_cart_page : cpu_page;
wire [13:0] service_cpu_offset = use_mmu ? mmu_cart_offset : cpu_offset;

assign sdram_dq = memory_dq_oe ? memory_dq : 16'hzzzz;
assign observed_dq = sdram_dq;

plus_mmu mmu
(
	.clk(clk),
	.reset(reset),
	.plus_mode(1'b1),
	.gx4000(1'b0),
	.io_rd(1'b0),
	.io_wr(1'b0),
	.mem_rd(mmu_mem_rd),
	.A(mmu_A),
	.D(8'h00),
	.exp_n(1'b1),
	.board_present(1'b0), .board_read(), .ext_romdis(1'b0),
	.cart_valid(mmu_cart_valid),
	.cart_page(mmu_cart_page),
	.cart_offset(mmu_cart_offset),
	.cart_ready(mmu_cart_ready),
	.cart_granted(mmu_cart_granted),
	.cart_data(mmu_cart_data),
	.cart_busy(service_busy),
		.cart_own(mmu_cart_own),
		.cart_stall(mmu_cart_stall),
		.cart_dout(mmu_cart_dout),
		.asic_page_on(),
		.asic_unlocked(),
		.sna_load(1'b0),
		.sna_rmr2(8'd0),
		.sna_unlock(1'b0),
		.sna_ga_config(8'd0),
		.sna_romsel(8'd0),
		.sna_seq_state(5'd0),
		.snap_romsel(), .snap_mapping()
	);

wire [4:0] load_group_count;
wire [511:0] load_group_numbers;
wire [303:0] load_group_masks;
plus_cartridge_loader loader
(
	.clk(clk),
	.reset(reset),

	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.download(),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wait(cart_wait),
	.classic_mode(classic_mode), .set_active(set_active),
	.set_write(set_write), .set_done(boot_done), .set_slot(set_slot),
	.set_commit(set_commit), .set_mask(set_mask),
	.set_ignored(), .set_skipped(set_skipped),

	.load_begin(load_begin),
	.load_preserve(load_preserve),
	.load_group_count(load_group_count),
	.load_group_numbers(load_group_numbers),
	.load_group_masks(load_group_masks),
	.load_commit(load_commit),
	.load_abort(load_abort),
	.load_refused(cartridge_refused),
	.load_refused_classic(cartridge_refused_classic), .load_refused_groups(),
	.load_valid(load_valid),
	.load_page(load_page),
	.load_offset(load_offset),
	.load_data(load_data),
	.load_ready(load_ready),
	.ignored_roms(),
	.load_skipped()
);

wire [63:0] requested_status;
assign requested_plus_model = requested_status[34:33];
plus_load_model model_select (
	.clk(clk), .status({29'd0, menu_plus_model, 33'd0}),
	.reset_apply(reset), .fn_toggle(1'b0),
	.cpr_apply(load_published), .cpr_image_valid(image_valid),
	.sna_version(8'd0), .sna_plus_model(2'd0),
	.sna_prepare(1'b0),
	.plus_model(plus_model), .plus_model_requested(),
	.status_in(requested_status), .status_set(model_request)
);

wire rom_download, rom_valid;
wire [1:0] rom_bank;
wire [8:0] rom_page;
wire [13:0] rom_offset;
reg boot_wait;
reg boot_wr;
reg [22:0] boot_addr;
reg [1:0] boot_bank;
reg [7:0] boot_data;
assign boot_done = clkref && boot_wr && boot_wait;
initial begin
	boot_wait = 1'b0;
	boot_wr = 1'b0;
end
assign ioctl_wait = cart_wait | boot_wait;

// Main-port executor at the production clkref cadence. The controller's
// cartridge port independently holds requests until the SDRAM ack.
always @(posedge clk) begin
	if (rom_valid) begin
		boot_wait <= 1'b1;
		boot_addr <= {rom_page, rom_offset};
		boot_bank <= rom_bank;
		boot_data <= set_active ? load_data : ioctl_dout;
	end
	if (clkref) begin
		boot_wr <= boot_wait && !boot_wr;
		if (boot_done) boot_wait <= 1'b0;
	end
end

classic_rom_loader classic_loader (
	.clk(clk), .ioctl_download(ioctl_download), .ioctl_index(ioctl_index),
	.ioctl_file_ext("RO"), .ioctl_addr(ioctl_addr), .ioctl_wr(ioctl_wr),
	.set_active(set_active), .set_write(set_write), .set_slot(set_slot),
	.set_offset(load_offset), .set_commit(set_commit),
	.set_mask(set_mask), .set_skipped(set_skipped), .cold_boot_hold(1'b0),
	.menu_model(2'd0), .menu_slot(5'd0),
	.write_done(boot_done), .write_last_byte(&boot_addr[13:0]),
	.write_commit(boot_done), .write_bank(boot_bank), .write_page(boot_addr[22:14]),
	.reset_apply(reset), .language_request(2'd0), .firmware_language(),
	.read_enable(classic_mode), .read_bank(2'd0), .read_page(classic_read_page),
	.read_page_mapped(classic_mapped_page), .read_bank_mapped(),
	.classic_mode(classic_mode), .rom_set_upper(),
	.rom_set_skipped(rom_set_skipped),
	.rom_download(rom_download), .addr_valid(rom_valid),
	.initial_bank(rom_bank), .dest_a_hi(rom_page), .dest_a_lo(rom_offset), .promote()
);

plus_cartridge_memory service
(
	.clk(clk),
	.cold_reset(reset),
	.detach(1'b0),
	.load_is_cro(set_active),

	.load_begin(load_begin),
	.load_preserve(load_preserve),
	.load_group_count(load_group_count),
	.load_group_numbers(load_group_numbers),
	.load_group_masks(load_group_masks),
	.load_commit(load_commit),
	.load_abort(load_abort),
	.load_valid(load_valid),
	.load_page(load_page),
	.load_offset(load_offset),
	.load_data(load_data),
	.load_ready(load_ready),

	.cpu_valid(service_cpu_valid),
	.cpu_page(service_cpu_page),
	.cpu_offset(service_cpu_offset),
	.cpu_ready(mmu_cart_ready),
	.cpu_granted(mmu_cart_granted),
	.cpu_data(mmu_cart_data),

	.load_published(load_published),
	.image_valid(image_valid),
	.extended_block(extended_block),
	.busy(service_busy),

	.mem_req(mem_req),
	.mem_write(mem_write),
	.mem_bank(mem_bank),
	.mem_addr(mem_addr),
	.mem_wdata(mem_wdata),
	.mem_ack(mem_ack),
	.mem_grant(mem_grant),
	.mem_rdata(mem_rdata)
);

assign cpu_ready = mmu_cart_ready;
assign cpu_data = mmu_cart_data;

sdram dut
(
	.SDRAM_DQ(sdram_dq),
	.SDRAM_A(sdram_a),
	.SDRAM_DQML(sdram_dqml),
	.SDRAM_DQMH(sdram_dqmh),
	.SDRAM_BA(sdram_ba),
	.SDRAM_nCS(unused_sdram_ncs),
	.SDRAM_nWE(sdram_nwe),
	.SDRAM_nRAS(sdram_nras),
	.SDRAM_nCAS(sdram_ncas),
	.SDRAM_CLK(unused_sdram_clk),
	.SDRAM_CKE(unused_sdram_cke),
	.init(init),
	.ready(debug_ready),
	.clk(clk),
	.clkref(clkref),
	.bank(boot_bank),
	.din(boot_data),
	.dout(unused_dout),
	.addr(boot_addr),
	.oe(1'b0),
	.we(boot_wr),
	.cart_req(mem_req),
	.cart_wr(mem_write),
	.cart_bank(mem_bank),
	.cart_addr(mem_addr),
	.cart_din(mem_wdata),
	.cart_dout(mem_rdata),
	.cart_ack(mem_ack),
	.cart_grant(mem_grant),
	.vram_dout(unused_vram_dout),
	.vram_ready(),
	.vram_addr(23'd0),
	.vram_bank(2'b00),
	.tape_addr(23'd0),
	.tape_din(8'd0),
	.tape_dout(unused_tape_dout),
	.tape_wr(1'b0),
	.tape_wr_ack(unused_tape_wr_ack),
	.tape_rd(1'b0),
	.tape_rd_ack(unused_tape_rd_ack)
);

assign debug_q = dut.q;

endmodule

// Quartus supplies this primitive. The functional test only needs the module
// to elaborate; SDRAM_CLK phase is outside the controller arbitration contract.
module altddio_out
#(
	parameter extend_oe_disable = "OFF",
	parameter intended_device_family = "Cyclone V",
	parameter invert_output = "OFF",
	parameter lpm_hint = "UNUSED",
	parameter lpm_type = "altddio_out",
	parameter oe_reg = "UNREGISTERED",
	parameter power_up_high = "OFF",
	parameter width = 1
)
(
	input                 datain_h,
	input                 datain_l,
	input                 outclock,
	output                dataout,
	input                 aclr,
	input                 aset,
	input                 oe,
	input                 outclocken,
	input                 sclr,
	input                 sset
);

assign dataout = outclock ? datain_h : datain_l;

endmodule
