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
    // AS4C32M16SB Rev 1.4 p23 n11 and MT48LC16M16A2 Rev W p44.
    // A controller clock is 1/64 MHz in production (the stub rounds to 16 ns).
    // Observe command pins independently of the sequencer and its slot counter.
    int stable_edges, last_cmd, stage;
    wire [2:0] command = {dut.SDRAM_nRAS, dut.SDRAM_nCAS, dut.SDRAM_nWE};
    always @(negedge clk) begin
        if (dut.sdram.init) begin
            stable_edges = 0;
            stage = 0;
        end else if (stage < 4) begin
            stable_edges++;
            // Allow an already admitted slot to retire on a warm loss.
            if (stable_edges > 8 && !dut.reset)
                $fatal(1, "machine ran at edge %0d before SDRAM startup", stable_edges);
            if (command != 3'b111) begin
                $display("startup edge=%0d cmd=%b A=%h BA=%d", stable_edges, command, dut.SDRAM_A, dut.SDRAM_BA);
                case(stage)
                    0: begin
                        check(stable_edges > 12800, "PRE before 200 us at 64 MHz");
                        check(command == 3'b010 && dut.SDRAM_A[10], "PRE all banks first");
                    end
                    1: check(command == 3'b001 && stable_edges-last_cmd >= 2, "first REF after tRP");
                    2: check(command == 3'b001 && stable_edges-last_cmd >= 5, "second REF after tRFC");
                    3: check(command == 3'b000 && stable_edges-last_cmd >= 5 &&
                             dut.SDRAM_A == 13'h220 && dut.SDRAM_BA == 0, "BL1 CL2 MRS after tRFC");
                endcase
                last_cmd = stable_edges;
                stage++;
            end
            if (dut.sdram_cart_grant) check(0, "client admitted before MRS");
        end else if (stable_edges-last_cmd < 2) begin
            stable_edges++;
            if (stable_edges-last_cmd < 2) check(command == 3'b111, "missing tMRD");
        end
    end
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
        repeat (17000) @(negedge clk);
        check(stage == 4 && !dut.sdram.init && grants > 0, "held request admitted after initialization");
        cart_req = 0;
        #1 reset_pin = 0;
        #1 check(dut.reset_apply && dut.sna_parser_reset, "release cannot bypass the clock");
        // Main can spend time reading the core ID and parsing a launcher
        // after the GPO reset releases but before sending its first status.
        repeat (64) begin
            @(negedge clk);
            if (!dut.reset || !dut.reset_apply || dut.ioctl_wait)
                $fatal(1, "machine ran or blocked Main before initial status");
        end
        status[0] = 1;
        repeat (4) @(negedge clk);
        status[0] = 0;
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

        // Video sync menu decode in Amstrad.sv: OSD Full (0), CTM-644 (exp.) (1),
        // Raw CRT (2), Raw pixels (3) map to internal sync_filter 0, 3, 2, 1 for
        // both the motherboard and the OSD capability mask.
        begin
            localparam bit [1:0] EXPECTED_SYNC [4] = '{2'd0, 2'd3, 2'd2, 2'd1};
            for (int m = 0; m < 4; m++) begin
                status[36:35] = m[1:0];
                #1;
                check(dut.motherboard.sync_filter == EXPECTED_SYNC[m] &&
                      dut.status_menumask[6] == (m == 1),
                      $sformatf("video sync menu %0d -> internal %0d, mask6=%0b",
                                m, dut.motherboard.sync_filter, dut.status_menumask[6]));
            end
            status[36:35] = 2'd0;
            #1;
        end

        // A PLL can lose lock while its output clock is absent.
        @(negedge clk);
        stopped = 1;
        old_pre = precharges;
        old_mode = mode_sets;
        old_apply = applies;
        dut.motherboard.asic_page.pri_r = 8'h55;
        #3 locked = 0;
        #40 locked = 1;
        #8 stopped = 0;
        repeat (17000) @(negedge clk);
        check(stage == 4 && precharges == old_pre+1 && mode_sets == old_mode+1 && !dut.sdram.init,
              "stopped-clock lock loss reruns SDRAM initialization exactly once");
        // The CPU must not restart against ASIC state from before the loss.
        check(applies > old_apply && !dut.reset && dut.motherboard.asic_page.pri_r == 0,
              "lock loss resets the CPU and the Plus ASIC together");
        if (failures != 0) $fatal(1, "%0d input isolation failures", failures);
        $display("PASS emu reset, DB9 input and PLL lock recovery");
        $finish;
    end
endmodule
