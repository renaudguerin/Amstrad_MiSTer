// Send file commands through hps_io so truncation at any port is visible.
module hps_loader_test;
    timeunit 1ns;
    timeprecision 1ns;

    bit clk, enable, strobe;
    bit [15:0] data;
    wire [45:0] bus;
    assign bus[35:33] = {enable, 1'b0, strobe};
    assign bus[31:16] = data;
    always #1 clk = !clk;
    emu dut (.CLK_50M(clk), .RESET(1'b0), .HPS_BUS(bus));

    int bytes_seen, tape_writes, boot_writes;
    bit [26:0] last_addr;
    always @(posedge clk) begin
        if (dut.ioctl_wr) begin
            bytes_seen++;
            last_addr = dut.ioctl_addr;
        end
        if (dut.tape_wr && dut.tape_wr_ack) tape_writes++;
        if (dut.ce_ref && dut.boot_wr && dut.romdl_wait)
            boot_writes++;
    end

    task automatic word_in(input bit [15:0] value);
        enable = 1;
        data = value;
        strobe = 1;
        @(negedge clk);
        strobe = 0;
        @(negedge clk);
    endtask

    task automatic deselect;
        enable = 0;
        repeat (3) @(negedge clk);
    endtask

    // Both cartridge formats start with RIFF. Check the first byte while
    // the transfer is active, before EOF rejects the incomplete header.
    wire cpr_error = dut.cartridge_loader.cpr.state == dut.cartridge_loader.cpr.STATE_ERROR;
    wire cro_error = dut.cartridge_loader.cro.mode == dut.cartridge_loader.cro.M_ERROR;
    wire set_error = dut.classic_rom_loader.classic_cro_parser.mode ==
                     dut.classic_rom_loader.classic_cro_parser.M_ERROR;

    task automatic transfer(input bit [15:0] slot, input bit [26:0] offset, input bit accept);
        int before_bytes, before_tape, before_boot;
        before_bytes = bytes_seen;
        before_tape = tape_writes;
        before_boot = boot_writes;
        word_in('h55); word_in(slot); deselect(); // FIO_FILE_INDEX
        word_in('h53); word_in(1);                // FIO_FILE_TX with start address
        word_in(offset[15:0]); word_in({5'd0, offset[26:16]}); deselect();
        word_in('h54); word_in("R"); deselect(); // FIO_FILE_TX_DAT
        repeat (64) @(negedge clk);
        if (bytes_seen != before_bytes + 1 || last_addr != offset || bus[37])
            $fatal(1, "host failed to deliver %h or stalled", offset);
        case (slot)
            8: if (cpr_error != !accept) $fatal(1, "CPR start at %h", offset);
            'h48: if (cro_error != !accept || set_error != !accept)
                $fatal(1, "CRO start at %h", offset);
            default: if (tape_writes - before_tape != int'(accept && slot == 4) ||
                         boot_writes - before_boot != int'(accept && slot != 4))
                $fatal(1, "slot %d offset %h tape writes %d boot writes %d",
                       slot, offset, tape_writes - before_tape, boot_writes - before_boot);
        endcase
        word_in('h53); word_in(0); deselect();
        repeat (16) @(negedge clk);
    endtask

    // A command already in hps_io can deliver ioctl_wr after wait asserts.
    // Check physical writes, including the first byte before SDRAM is online.
    int writes, failures;
    bit [1:0] bank;
    bit [12:0] row;
    bit [22:0] addr;
    bit [7:0] payload;
    bit locked = 1;
    initial force dut.locked = locked;
    always @(negedge clk) begin
        case ({dut.SDRAM_nRAS, dut.SDRAM_nCAS, dut.SDRAM_nWE})
            3'b011: row = dut.SDRAM_A;
            3'b100: begin
                writes++;
                bank = dut.SDRAM_BA;
                addr = {dut.SDRAM_A[8], row, dut.SDRAM_A[7:0], dut.SDRAM_DQML};
                payload = dut.SDRAM_DQML ? dut.SDRAM_DQ[15:8] : dut.SDRAM_DQ[7:0];
                if (dut.SDRAM_DQML == dut.SDRAM_DQMH) $fatal(1, "bad byte mask");
            end
            default:;
        endcase
    end

    // A q1 strobe reaches ioctl_wr at q3.
    // Close admission at q6 for byte zero. Lose lock after admission at
    // q1 for the final byte, so only its length still needs preserving.
    task automatic tape_relock;
        int prev;
        word_in('h55); word_in(4); deselect();
        word_in('h53); word_in('hff); deselect();
        word_in('h54);
        for (int n = 0; n < 2; n++) begin
            prev = writes;
            repeat (8) begin
                if (dut.sdram.q == 1) break;
                @(negedge clk);
            end
            word_in(n == 0 ? 'ha5 : 'h3f);
            repeat (n == 0 ? 1 : 4) @(negedge clk);
            locked = 0;
            @(negedge clk);
            locked = 1;
            @(negedge clk);
            if (!dut.sdram.init || !dut.tape_wr ||
                (n == 0 ? dut.sdram.q != 6 : dut.sdram.q != 1 || !dut.sdram.tape_req))
                $fatal(1, "missed tape loss phase %0d", n);
            repeat (32) @(negedge clk);
            if (!dut.reset || !dut.tape_reset || !bus[37] || writes != prev+n)
                $fatal(1, "wrong reset or write count during relock");
            repeat (17000) @(negedge clk);
            if (bus[37] || writes != prev+1 || bank != 3 || addr != 'h100000 + 23'(n) ||
                payload != (n == 0 ? 'ha5 : 'h3f)) begin
                $display("FAIL tape byte %0d lost or repeated across relock", n);
                failures++;
            end
        end
        deselect();
        // The final TX 00 strobe can coincide with synchronized loss.
        // Download then falls before SDRAM closes the following slot.
        word_in('h53);
        repeat (8) begin
            if (dut.sdram.q == 0) break;
            @(negedge clk);
        end
        locked = 0;
        @(negedge clk);
        locked = 1;
        @(negedge clk);
        if (!dut.sdram.init || dut.sdram.q != 2 || !dut.tape_download)
            $fatal(1, "missed tape EOF phase");
        word_in(0); deselect();
        repeat (17000) @(negedge clk);
        if (!dut.tape_ready || dut.tape_last_addr != 1 || dut.tape_play_addr != 0 || dut.tape_reset) begin
            $display("FAIL final tape length lost across relock");
            failures++;
        end
        transfer(4, 0, 1);
        if (dut.tape_last_addr != 0 || addr != 'h100000 || payload != "R")
            $fatal(1, "fresh tape failed to replace the image");
    endtask

    task automatic first_byte(input int slot, input int loss_phase = -1);
        int prev;
        prev = writes;
        word_in('h55); word_in(slot[15:0]); deselect();
        word_in('h53); word_in(1); deselect();
        word_in('h54);
        if (loss_phase >= 0)
            repeat (8) begin
                if (dut.sdram.q == 3) break;
                @(negedge clk);
            end
        word_in('ha5);
        enable = 0;
        @(negedge clk);
        // The slot is already open at q7, so loss at q0 or later must let
        // the launched write finish without replaying the byte.
        if (loss_phase >= 0) begin
            repeat (loss_phase) @(negedge clk);
            locked = 0;
            @(negedge clk);
            locked = 1;
            @(negedge clk);
            if (!dut.boot_wr || dut.sdram.q != loss_phase[2:0] || !dut.sdram.init)
                $fatal(1, "missed test phase");
        end
        repeat (32) @(negedge clk);
        if (!bus[37] || writes != prev + int'(loss_phase >= 0)) begin
            $display("FAIL slot %d loss phase %d premature release or bad write count", slot, loss_phase);
            failures++;
        end
        repeat (17000) @(negedge clk);
        if (bus[37] || writes != prev+1 || payload != 'ha5 ||
            (slot == 0 ? (addr != 0 || bank != 0) : (addr != 'h100000 || bank != 3))) begin
            $display("FAIL slot %d loss phase %d expected one write, saw %d at %d:%h data %h",
                     slot, loss_phase, writes-prev, bank, addr, payload);
            failures++;
        end
        word_in('h53); word_in(0); deselect();
        repeat (32) @(negedge clk);
    endtask

    initial begin
        repeat (16) @(negedge clk);
        first_byte(0);
        first_byte(0, 0);
        first_byte(0, 1);
        tape_relock();
        if (failures != 0) $fatal(1, "%d startup failures", failures);
        for (int slot = 0; slot <= 'h48; slot++) begin
            if (!(slot inside {0, 4, 5, 8, 9, 'h48})) continue;
            transfer(slot[15:0], 0, 1);
            transfer(slot[15:0], 'h2000000, 0);
            transfer(slot[15:0], 'h4000000, 0);
            transfer(slot[15:0], 0, 1);
        end
        $display("PASS tape relock and firmware, tape, Dandanator, slot ROM, CPR and CRO host address boundaries");
        $finish;
    end
endmodule
