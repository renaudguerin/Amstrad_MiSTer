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

classic_rom_loader loader (
    .clk(clk),
    .ioctl_download(ioctl_download), .ioctl_index(ioctl_index),
    .ioctl_file_ext(ioctl_file_ext), .ioctl_addr(ioctl_addr),
    .ioctl_wr(ioctl_wr), .ioctl_dout(ioctl_dout), .cold_boot_hold(cold_boot_hold),
    .menu_model(menu_model), .menu_slot(menu_slot),
    .write_done(write_done), .write_last_byte(write_last_byte),
    .write_commit(write_commit), .write_bank(write_bank), .write_page(write_page),
    .reset_apply(reset_apply), .language_request(language_request),
    .firmware_language(firmware_language),
    .read_enable(!plus_mode && !dan_ena), .read_bank(read_bank),
    .read_page(mf2_read ? 9'h0ff : mem_addr[22:14]),
    .read_page_mapped(read_page_mapped), .read_bank_mapped(read_bank_mapped),
    .classic_mode(!plus_mode), .rom_set_upper(rom_set_upper), .rom_set_ignored(rom_set_ignored),
    .rom_set_skipped(rom_set_skipped), .cro_use_cart(), .cro_use_rom_set(),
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
