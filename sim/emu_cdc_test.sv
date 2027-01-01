// Exercise the emu boundary with the vendor PLL stub. This checks digital
// isolation and recovery. Physical synchronizer placement needs a fit.
module emu_cdc_test;
    timeunit 1ns;
    timeprecision 1ns;
    bit clk, stopped, locked, osd;
    bit reset_pin = 1, cart_req = 1;
    bit [6:0] pins = '1;
    bit [127:0] status;
    bit [10:0] ps2_key = 0;
    bit [7:0] port_c = 8'd9;
    always #8 if (!stopped) clk = !clk;

    emu dut (.CLK_50M(clk), .RESET(reset_pin), .USER_IN(pins), .OSD_STATUS(osd));
    initial begin
        force dut.locked = locked;
        force dut.status = status;
        force dut.ps2_key = ps2_key;
        force dut.sdram_cart_req = cart_req;
        force dut.motherboard.portC = port_c; // matrix row selector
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

    task automatic send_key(input bit extended, input bit press, input bit [7:0] code);
        ps2_key = {~ps2_key[10], press, extended, code};
        repeat (2) @(negedge clk);
    endtask

    task automatic check_rows(input bit [7:0] exp_row1, input bit [7:0] exp_row2, input string what);
        bit [7:0] r1, r2;
        port_c = 8'd1;
        #1 r1 = dut.motherboard.kbd_out;
        port_c = 8'd2;
        #1 r2 = dut.motherboard.kbd_out;
        port_c = 8'd9;
        #1;
        check(r1 == exp_row1 && r2 == exp_row2,
              $sformatf("%s: row1=%h (exp %h), row2=%h (exp %h)", what, r1, exp_row1, r2, exp_row2));
    endtask

    // CPC firmware INKEY numbers, in matrix order. Check every row so a
    // numeric dot that also triggers punctuation cannot pass.
    task automatic matrix(input logic [79:0] held, input string label);
        for (int row = 0; row < 10; row++) begin
            port_c = row[7:0];
            #1;
            check(dut.motherboard.kbd_out == ~held[row*8+:8],
                  $sformatf("%s row %0d got %h expected %h", label, row,
                            dut.motherboard.kbd_out, ~held[row*8+:8]));
        end
    endtask

    task automatic tap(input bit [8:0] scan, input logic [79:0] held);
        send_key(scan[8], 1, scan[7:0]);
        matrix(held, $sformatf("press %h", scan));
        send_key(scan[8], 0, scan[7:0]);
        matrix(0, $sformatf("release %h", scan));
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
        osd = 0;

        // Video sync menu decode in Amstrad.sv: OSD Full (0), CTM-644 (exp.) (1),
        // Raw CRT (2), Raw pixels (3) map to internal sync_filter 0, 3, 2, 1 for
        // both the motherboard and the OSD capability mask.
        begin
            localparam bit [1:0] EXPECTED_SYNC [4] = '{2'd0, 2'd3, 2'd2, 2'd1};
            for (int m = 0; m < 4; m++) begin
                status[36:35] = m[1:0];
                #1;
                check(dut.motherboard.sync_filter == EXPECTED_SYNC[m] &&
                      dut.status_menumask[6] == (m == 1 || m == 2),
                      $sformatf("video sync menu %0d -> internal %0d, mask6=%0b",
                                m, dut.motherboard.sync_filter, dut.status_menumask[6]));
            end
            status[36:35] = 2'd0;
            #1;
        end

        // Legacy layout retains the installed build's Right Shift setting.
        begin
            status[68] = 1;
            // Retired bit 22 must not select Shift.
            status[22] = 1'b1;
            status[65:64] = 2'd0;
            send_key(0, 1, 8'h59);
            check_rows(8'hff, 8'hbf, "Right Shift Backslash ignores retired bit 22");
            // Overlap with ISO backslash (0x61).
            send_key(0, 1, 8'h61);
            send_key(0, 0, 8'h59);
            check_rows(8'hff, 8'hbf, "ISO backslash stays held after Right Shift release");
            send_key(0, 0, 8'h61);
            check_rows(8'hff, 8'hff, "Backslash clears when both release");
            status[22] = 1'b0;

            // Right Shift as Shift + Left Shift overlap in both release orders.
            status[65:64] = 2'd1;
            send_key(0, 1, 8'h59);
            check_rows(8'hff, 8'hdf, "Right Shift as Shift");
            send_key(0, 1, 8'h12);
            send_key(0, 0, 8'h59);
            check_rows(8'hff, 8'hdf, "Left Shift stays held after Right Shift release");
            send_key(0, 1, 8'h59);
            send_key(0, 0, 8'h12);
            check_rows(8'hff, 8'hdf, "Right Shift stays held after Left Shift release");
            send_key(0, 0, 8'h59);
            check_rows(8'hff, 8'hff, "Shift clears when both release");

            // Left Windows + Insert overlap + Shift+Ctrl+Copy chord.
            send_key(1, 1, 8'h1f);
            check_rows(8'hfd, 8'hff, "Left Windows sends Copy");
            send_key(1, 1, 8'h70); // Insert (extended 0x70)
            send_key(1, 0, 8'h1f);
            check_rows(8'hfd, 8'hff, "Insert Copy stays held after Left Windows release");
            send_key(1, 1, 8'h1f);
            send_key(1, 0, 8'h70);
            check_rows(8'hfd, 8'hff, "Left Windows stays held after Insert release");
            send_key(1, 0, 8'h1f);
            check_rows(8'hff, 8'hff, "Copy clears when both release");

            send_key(0, 1, 8'h12); // Left Shift
            send_key(0, 1, 8'h14); // Left Ctrl
            send_key(1, 1, 8'h1f); // Left Windows -> Copy
            check_rows(8'hfd, 8'h5f, "Left Shift + Ctrl + Left Windows Copy chord");
            send_key(1, 0, 8'h1f);
            check_rows(8'hff, 8'h5f, "Releasing Copy preserves Left Shift + Ctrl");
            send_key(0, 0, 8'h14);
            send_key(0, 0, 8'h12);
            check_rows(8'hff, 8'hff, "Chord releases cleanly");

            // Switching modes while Right Shift is held must not strand keys.
            status[65:64] = 2'd1;
            send_key(0, 1, 8'h59);
            check_rows(8'hff, 8'hdf, "Held Right Shift starts as Shift");
            status[65:64] = 2'd2;
            check_rows(8'hff, 8'hbf, "Saved Copy setting now selects Backslash");
            status[65:64] = 2'd0;
            check_rows(8'hff, 8'hbf, "Held Right Shift switches cleanly to Backslash");
            send_key(0, 0, 8'h59);
            check_rows(8'hff, 8'hff, "Held Right Shift releases after mode switches");

            // Reset clears both held keys.
            status[65:64] = 2'd2;
            send_key(0, 1, 8'h59);
            send_key(1, 1, 8'h1f);
            check_rows(8'hfd, 8'hbf, "Left Windows and Right Shift held before reset");
            reset_pin = 1;
            repeat (6) @(negedge clk);
            reset_pin = 0;
            repeat (12) @(negedge clk);
            check_rows(8'hff, 8'hff, "Reset clears Left Windows and Right Shift");
            status[65:64] = 2'd0;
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
        // One compact ANSI route per CPC key, using Main's Set 2 codes.
        // INKEY 72..78 belong to joystick 0. Bit 8 denotes an E0 prefix.
        begin
            localparam bit [8:0] keys [72] = '{
                'h175,'h174,'h172,'h01,'h0b,'h04,'h111,'h17a,
                'h16b,'h11f,'h83,'h0a,'h03,'h05,'h06,'h09,
                'h171,'h5b,'h5a,'h5d,'h0c,'h59,'h0e,'h14,
                'h55,'h4e,'h54,'h4d,'h52,'h4c,'h4a,'h49,
                'h45,'h46,'h44,'h43,'h4b,'h42,'h3a,'h41,
                'h3e,'h3d,'h3c,'h35,'h33,'h3b,'h31,'h29,
                'h36,'h2e,'h2d,'h2c,'h34,'h2b,'h32,'h2a,
                'h25,'h26,'h24,'h1d,'h1b,'h23,'h21,'h22,
                'h16,'h1e,'h76,'h15,'h0d,'h1c,'h58,'h1a};
            localparam bit [7:0] digits [10] = '{
                'h70,'h69,'h72,'h7a,'h6b,'h73,'h74,'h6c,'h75,'h7d};
            localparam int numbers [10] = '{15,13,14,5,20,12,4,10,11,3};
            localparam int symbols [10] = '{9,6,2,7,8,9,1,10,0,3};
            status[68] = 0;
            #1 check(!dut.status_menumask[15], "default hides Right Shift");
            pins = '1;
            repeat (16) @(negedge clk);
            for (int k = 0; k < 72; k++) tap(keys[k], 80'd1 << k);
            tap('h66, 80'd1 << 79);
            for (int k = 0; k < 10; k++) tap({1'b0,digits[k]}, 80'd1 << numbers[k]);
            tap('h79, (80'd1 << 21) | (80'd1 << 28));
            tap('h7c, (80'd1 << 21) | (80'd1 << 29));
            tap('h7b, 80'd1 << 25);
            tap('h14a, 80'd1 << 30);
            tap('h169, 'h40);
            tap('h15a, 'h40);
            tap('h71, 'h80);
            tap('h61, 80'd1 << 22);
            send_key(0, 1, 'h14);
            send_key(1, 1, 'h11);
            matrix('h800040, "Ctrl + AltGr");
            send_key(0, 0, 'h14);
            send_key(1, 1, 'h5a);
            send_key(1, 0, 'h11);
            matrix('h40, "keypad Enter survives AltGr release");
            status[68] = 1;
            matrix('h40000, "legacy keypad Enter becomes Return");
            send_key(1, 0, 'h5a);
            tap('h111, 0);
            tap('h0e, 0);
            tap('h71, 80'd1 << 31);
            status[68] = 0;
            send_key(0, 1, 'h71);
            status[23] = 1;
            matrix('h10000, "Symbols keypad decimal becomes CLR");
            send_key(0, 0, 'h71);
            for (int k = 0; k < 10; k++) tap({1'b0,digits[k]}, 80'd1 << symbols[k]);
            tap('h15a, 'h40);
            status[23] = 0;
            send_key(0, 1, 'h61);
            send_key(0, 1, 'h0e);
            send_key(0, 0, 'h61);
            matrix('h400000, "grave survives ISO key release");
            send_key(0, 0, 'h0e);
            send_key(0, 1, 'h59);
            matrix('h200000, "default Right Shift");
            send_key(0, 1, 'h12);
            send_key(0, 0, 'h59);
            matrix('h200000, "Left Shift survives Right Shift release");
            send_key(0, 0, 'h12);
            send_key(1, 1, 'h14);
            send_key(0, 1, 'h14);
            send_key(0, 0, 'h14);
            matrix('h800000, "Right Ctrl survives Left Ctrl release");
            send_key(1, 1, 'h11);
            send_key(0, 1, 'h0e);
            send_key(0, 1, 'h71);
            send_key(0, 1, 'h70);
            matrix('hc080c0, "held aliases before reset");
            reset_pin = 1;
            repeat (6) @(negedge clk);
            reset_pin = 0;
            repeat (12) @(negedge clk);
            matrix(0, "reset releases aliases");
            status[68] = 1;
            #1 check(dut.status_menumask[15], "legacy shows Right Shift");
        end
        if (failures != 0) $fatal(1, "%0d input isolation failures", failures);
        $display("PASS emu reset, DB9 input and PLL lock recovery");
        $finish;
    end
endmodule
