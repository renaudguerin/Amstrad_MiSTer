// Drive emu only at its pins. The CPU and cartridge taps observe the
// first restored opcode and every cycle of its ownership window.
module plus_rom_board_test(
    input clk, strobe, input [1:0] enable, input [15:0] word_in,
    output wait_host, input [15:0] mem_data, input mem_drive,
    output [2:0] cmd, output [1:0] ba, output [12:0] sa,
    output [1:0] dqm, output [15:0] dq,
    output restored, rd, m1, cart, output [15:0] addr, output [7:0] din
);
    wire [45:0] bus;
    assign bus[35:33] = {enable, strobe};
    assign bus[31:16] = word_in;
    assign wait_host = bus[37];
    wire [15:0] mem;
    assign mem = mem_drive ? mem_data : 16'hzzzz;
    assign dq = mem;
    emu dut (.CLK_50M(clk), .RESET(1'b0), .HPS_BUS(bus), .USER_IN(7'h7f),
             .SDRAM_DQ(mem), .SDRAM_A(sa), .SDRAM_BA(ba),
             .SDRAM_nRAS(cmd[2]), .SDRAM_nCAS(cmd[1]), .SDRAM_nWE(cmd[0]),
             .SDRAM_DQML(dqm[0]), .SDRAM_DQMH(dqm[1]));
    assign restored = dut.sna_start;
    assign rd = dut.mem_rd;
    assign m1 = dut.m1;
    assign addr = dut.cpu_addr;
    assign din = dut.motherboard.cpu_data_bus;
    assign cart = dut.plus_cart_valid | dut.plus_cart_own | dut.plus_cart_stall;
endmodule
