// Exercise the emu boundary with the vendor PLL stub. This checks digital
// isolation and recovery. Physical synchronizer placement needs a fit.
module emu_cdc_test;
    timeunit 1ns;
    timeprecision 1ns;
    bit clk, stopped, locked, osd;
    bit reset_pin = 1, cart_req = 1;
    bit [6:0] pins = '1;
    bit [63:0] status;
    always #8 if (!stopped) clk = !clk;

    emu dut (.CLK_50M(clk), .RESET(reset_pin), .USER_IN(pins), .OSD_STATUS(osd));
    initial begin
        force dut.locked = locked;
        force dut.status = status;
        force dut.sdram_cart_req = cart_req;
        force dut.motherboard.portC = 8'd9; // read joystick 1 in the keyboard matrix
    end

    int failures, applies, grants, precharges, mode_sets;
    task automatic check(input bit ok, input string message);
        if (!ok) begin
            $display("FAIL %s", message);
            failures++;
        end
    endtask

    always @(posedge clk) if (dut.reset_apply) applies++;
    // Observe registered commands on the SDRAM sampling edge.
    always @(negedge clk) begin
        if (dut.sdram_cart_grant) grants++;
        case ({dut.SDRAM_nRAS, dut.SDRAM_nCAS, dut.SDRAM_nWE})
            3'b010: precharges++;
            3'b000: mode_sets++;
            default:;
        endcase
    end

    initial begin
        int old_pre, old_mode, old_apply;
        status[62:61] = 1;
        repeat (320) @(negedge clk);
        check(dut.reset && dut.sdram.init && grants == 0, "startup excludes clients while unlocked");
        #1 locked = 1;
        #1 check(dut.sdram.init, "lock cannot release SDRAM between clocks");
        repeat (320) @(negedge clk);
        check(!dut.sdram.init && grants > 0, "held request admitted after initialization");
        cart_req = 0;
        #1 reset_pin = 0;
        #1 check(dut.reset_apply && dut.sna_parser_reset, "release cannot bypass the clock");
        repeat (12) @(negedge clk);
        check(!dut.reset && !dut.reset_apply, "machine released");

        // A one-period external request must reach every apply owner once.
        old_apply = applies;
        status[40:39] = 2;
        #1 reset_pin = 1;
        pins[1] = 0; // active-low Up
        #1 check(!dut.reset_apply && !dut.sna_parser_reset && !dut.plus_asic_reset &&
                 dut.motherboard.kbd_out == 8'hff, "raw reset and DB9 isolated between clocks");
        #10 check(!dut.reset_apply && dut.motherboard.kbd_out == 8'hff,
                  "first input sample cannot drive the machine");
        #5 reset_pin = 0;
        repeat (12) @(negedge clk);
        check(applies == old_apply+1 && dut.firmware_language == 2 && !dut.reset,
              "one firmware apply and reset release");
        check(dut.motherboard.kbd_out == 8'hfe, "held Up reaches keyboard row 9");
        osd = 1;
        #1 check(dut.motherboard.kbd_out == 8'hff, "local OSD masking remains immediate");

        // A PLL can lose lock while its output clock is absent.
        @(negedge clk);
        stopped = 1;
        old_pre = precharges;
        old_mode = mode_sets;
        #3 locked = 0;
        #40 locked = 1;
        #8 stopped = 0;
        repeat (320) @(negedge clk);
        check(precharges == old_pre+1 && mode_sets == old_mode+1 && !dut.sdram.init,
              "stopped-clock lock loss reruns SDRAM initialization exactly once");
        if (failures != 0) $fatal(1, "%0d input isolation failures", failures);
        $display("PASS emu reset, DB9 input and PLL lock recovery");
        $finish;
    end
endmodule
