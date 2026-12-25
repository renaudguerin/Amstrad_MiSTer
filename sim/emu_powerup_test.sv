// Start each GA against the real T80pa and SDRAM controller with an
// all-NOP bus. Unspecified initial state is randomized by the Make target.
// Only the host-side controls are fixed while Main prepares its first reset.
module emu_powerup_test;
    timeunit 1ns;
    timeprecision 1ns;
    bit clk = 0, reset_pin = 1, busy = 1;
    bit [127:0] host = 0;
    wire [45:0] bus;
    assign bus[35:33] = 0;
    assign bus[31:16] = 0;
    always #8 clk = !clk;

    wire [15:0] dq = 16'h0000;
    wire ddr_write;
    emu dut (.CLK_50M(clk), .RESET(reset_pin), .HPS_BUS(bus),
             .USER_IN('1), .OSD_STATUS(1'b0), .SDRAM_DQ(dq),
             .DDRAM_WE(ddr_write), .DDRAM_BUSY(busy));

    int requests = 0, reads = 0;
    bit old_oe = 0;
    always @(posedge clk) begin
        if (ddr_write) $fatal(1, "DDR write with markers and snapshot save off");
        if (dut.load_status_set) $fatal(1, "unexpected status publication");
        if (dut.key_nmi) $fatal(1, "unrequested NMI");
        old_oe <= dut.sdram.oe;
        if (!dut.reset) begin
            if (!old_oe && dut.sdram.oe) requests++;
            if (dut.sdram.ram_req && {dut.SDRAM_nRAS,dut.SDRAM_nCAS,dut.SDRAM_nWE} == 3'b101)
                reads++;
        end
    end

    initial begin
        if ($test$plusargs("TYPE4")) host[3:2] = 3;
        force dut.status = host;
        force dut.buttons = 0;
        force dut.ps2_key = 0;
        force dut.ioctl_download = 0;
        force dut.ioctl_wr = 0;
        repeat (4) @(negedge clk);
        busy = 0;
        repeat (17000) @(negedge clk);
        reset_pin = 0;
        repeat (64) @(negedge clk);
        host[0] = 1;
        repeat (8) @(negedge clk);
        host[0] = 0;
        repeat (4096) @(negedge clk);
        if (dut.reset || dut.motherboard.classic_crtc4 != $test$plusargs("TYPE4"))
            $fatal(1, "machine did not start in the requested profile");
        if (requests != 64 || reads != requests)
            $fatal(1, "NOP stream made %0d requests and %0d SDRAM reads", requests, reads);
        $finish;
    end
endmodule
