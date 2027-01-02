// Classic firmware loading through the production download front end, the
// upper-ROM presence map and the MMU. The C++ bench plays the SDRAM write
// executor of Amstrad.sv and holds the model banks.
module classic_rom_loader_test_top (
    input         clk,
    input         ioctl_download,
    input   [7:0] ioctl_index,
    input  [15:0] ioctl_file_ext,
    input  [26:0] ioctl_addr,
    input         ioctl_wr,
    input   [7:0] ioctl_dout,
    input         cold_boot_hold,
    input   [1:0] menu_model,
    input   [4:0] menu_slot,
    input         write_done,
    input         write_last_byte,
    input         write_commit,
    input   [1:0] write_bank,
    input   [8:0] write_page,
    input         reset_apply,
    input   [1:0] language_request,
    input         plus_mode,
    input         dan_ena,        // Dandanator paged in: production disables the remap
    input         mmu_reset,
    input         io_write,
    input  [15:0] cpu_a,
    input   [7:0] cpu_d,
    input         romen_n,
    input   [1:0] read_bank,
    input         mf2_read,       // Multiface 2 ROM read: Amstrad.sv forces page 0x0ff
    output        ioctl_wait,
    output  [7:0] write_data,
    output        rom_download,
    output        addr_valid,
    output  [1:0] initial_bank,
    output  [8:0] dest_a_hi,
    output [13:0] dest_a_lo,
    output        promote,
    output  [1:0] firmware_language,
    output  [8:0] read_page_mapped,
    output  [1:0] read_bank_mapped,
    output  [7:0] rom_set_ignored,
    output        rom_set_skipped
);
wire         rom_lookup, rom_present;
wire   [7:0] rom_slot;
wire  [15:0] rom_set_upper;
wire  [22:0] mem_addr;

wire set_active, set_write, set_commit, set_skipped;
wire [4:0] set_slot;
wire [17:0] set_mask;
wire [13:0] set_offset;
wire [7:0] set_data;
assign write_data = set_active ? set_data : ioctl_dout;

// Index 2 loads under reset even when a Plus model was selected.
cro_loader cro (
    .clk(clk), .cart_reset(1'b1), .classic_mode(!plus_mode),
    .ioctl_download(ioctl_download), .ioctl_index(ioctl_index),
    .ioctl_wr(ioctl_wr), .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout),
    .ioctl_wait(ioctl_wait), .active(set_active), .cart_download(),
    .set_write(set_write), .set_done(write_done), .set_slot(set_slot),
    .set_commit(set_commit), .set_mask(set_mask), .set_ignored(rom_set_ignored),
    .set_skipped(set_skipped), .load_data(set_data), .load_offset(set_offset),
    .load_ready(1'b0), .load_begin(), .load_commit(), .load_abort(),
    .load_group_count(), .load_group_numbers(), .load_group_masks(),
    .load_refused(), .load_refused_classic(), .load_refused_groups(), .load_valid(), .load_page(),
    .ignored_roms(), .load_skipped()
);

classic_rom_loader loader (
    .clk(clk),
    .ioctl_download(ioctl_download), .ioctl_index(ioctl_index),
    .ioctl_file_ext(ioctl_file_ext), .ioctl_addr(ioctl_addr),
    .ioctl_wr(ioctl_wr), .cold_boot_hold(cold_boot_hold),
    .set_active(set_active), .set_write(set_write), .set_slot(set_slot),
    .set_offset(set_offset), .set_commit(set_commit), .set_mask(set_mask), .set_skipped(set_skipped),
    .menu_model(menu_model), .menu_slot(menu_slot),
    .write_done(write_done), .write_last_byte(write_last_byte),
    .write_commit(write_commit), .write_bank(write_bank), .write_page(write_page),
    .reset_apply(reset_apply), .language_request(language_request),
    .firmware_language(firmware_language),
    .read_enable(!plus_mode && !dan_ena), .read_bank(read_bank),
    .read_page(mf2_read ? 9'h0ff : mem_addr[22:14]),
    .read_page_mapped(read_page_mapped), .read_bank_mapped(read_bank_mapped),
    .classic_mode(!plus_mode), .rom_set_upper(rom_set_upper),
    .rom_set_skipped(rom_set_skipped),
    .rom_download(rom_download), .addr_valid(addr_valid),
    .initial_bank(initial_bank), .dest_a_hi(dest_a_hi), .dest_a_lo(dest_a_lo),
    .promote(promote)
);

rom_presence_map presence (
    .clk(clk), .mark(write_commit && write_page[8]), .write_bank(write_bank),
    .write_slot(write_page[7:0]), .read_bank(read_bank),
    .lookup(rom_lookup), .read_slot(rom_slot), .rom_set_upper(rom_set_upper), .present(rom_present)
);

Amstrad_MMU mmu (
    .CLK(clk), .reset(mmu_reset), .banked_ram(2'd1), .romen_n(romen_n),
    .rom_lookup(rom_lookup), .rom_slot(rom_slot), .rom_present(rom_present),
    .io_WR(io_write), .D(cpu_d), .A(cpu_a), .sna_load(1'b0),
    .sna_ram_config(8'd0), .sna_rom_select(8'd0), .ram_A(mem_addr),
    .snap_rammap(), .snap_rampage(), .snap_rom_select_shadow()
);
endmodule
