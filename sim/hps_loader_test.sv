// Send file commands through hps_io so truncation at any port is visible.
module hps_loader_test;
    timeunit 1ns;
    timeprecision 1ns;

    bit clk, enable, uio, strobe;
    bit [15:0] data;
    wire [45:0] bus;
    assign bus[35:33] = {enable, uio, strobe};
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
        enable = !uio;
        data = value;
        strobe = 1;
        @(negedge clk);
        strobe = 0;
        @(negedge clk);
    endtask

    task automatic deselect;
        enable = 0;
        uio = 0;
        repeat (3) @(negedge clk);
    endtask

    // Observe publication rather than a partial parser state. Complete
    // the leading 'R' with a legal empty classic group on the shared path.
    int sets, refused;
    always @(posedge clk) begin
        if (dut.set_commit) sets++;
        if (dut.cart_load_refused) refused++;
    end

    task automatic four(input bit [31:0] chunk);
        for (int i = 3; i >= 0; i--) word_in({8'd0, chunk[i*8+:8]});
    endtask

    task automatic length_le(input int size);
        for (int i = 0; i < 4; i++) word_in({8'd0, size[i*8+:8]});
    endtask

    task automatic transfer(input bit [15:0] slot, input bit [26:0] offset, input bit accept);
        int before_bytes, before_tape, before_boot, before_sets, before_refused;
        before_refused = refused;
        before_sets = sets;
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
            // A valid first byte must survive until EOF. A bad start
            // address is refused immediately, before the header is complete.
            8, 'h88: if (!dut.cart_download || refused != before_refused + int'(!accept))
                $fatal(1, "cartridge %h start at %h", slot, offset);
            'h48: begin
                word_in('h54); word_in("I"); word_in("F"); word_in("F");
                length_le(12); four("CRO "); four("GRRO"); length_le(0);
                deselect();
            end
            default: if (tape_writes - before_tape != int'(accept && slot == 4) ||
                         boot_writes - before_boot != int'(accept && slot != 4))
                $fatal(1, "slot %d offset %h tape writes %d boot writes %d",
                       slot, offset, tape_writes - before_tape, boot_writes - before_boot);
        endcase
        word_in('h53); word_in(0); deselect();
        repeat (16) @(negedge clk);
        if (slot == 'h48 && (sets != before_sets + int'(accept) ||
                            refused != before_refused + int'(!accept)))
            $fatal(1, "CRO publication at start offset %h", offset);
    endtask

    // A late MF2 type closes the ROM and the file together. Stop before
    // the first staged byte retires. All 8 KiB must reach the boot writer
    // under reset before publication, including on the legacy index.
    task automatic buffered_set(input bit [15:0] slot);
        int before_sets, count;
        before_sets = sets;
        word_in('h55); word_in(slot); deselect();
        word_in('h53); word_in('hff); deselect();
        word_in('h54);
        four("RIFF"); length_le(8192+40); four("CRO ");
        four("GRRO"); length_le(8192+28);
        four("ROM "); length_le(8192+20);
        four("RDT "); length_le(8192);
        for (int i = 0; i < 8192; i++) word_in(i[15:0]);
        four("RTYP"); length_le(4); length_le(3);
        deselect();
        count = 0;
        if (!bus[37]) $fatal(1, "missing final CRO drain");
        word_in('h53); word_in(0); deselect();
        repeat (200000) begin
            if (sets != before_sets) break;
            if (dut.ce_ref && dut.boot_wr && dut.romdl_wait) begin
                if (!dut.reset || dut.boot_bank != 0 || dut.boot_a[13:0] != count[13:0] ||
                    dut.boot_dout != count[7:0]) $fatal(1, "CRO %h lost byte %d", slot, count);
                count++;
            end
            @(negedge clk);
        end
        if (sets != before_sets + 1 || count != 8192 || bus[37])
            $fatal(1, "CRO %h published after %d bytes", slot, count);
        repeat (32) @(negedge clk);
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

    // Main_MiSTer 75bce761 polls USER with the OSD hidden during MGL
    // playback. The synchronous file sender must finish before Main can
    // send the button release (user_io.cpp:2893-2932,3064-3117,3189).
    task automatic held_user_cart(input bit [15:0] slot);
        int prev;
        uio = 1;
        word_in(1); word_in(2); deselect(); // UIO_BUT_SW, USER down
        if (!dut.reset || dut.status[0]) $fatal(1, "expected USER reset alone");
        prev = writes;
        word_in('h55); word_in(slot); deselect();
        word_in('h53); word_in('hff); deselect();
        word_in('h54);
        // sys_top cannot return ACK for this command while wait stays high.
        repeat (32) begin
            if (!bus[37]) break;
            @(negedge clk);
        end
        if (bus[37]) $fatal(1, "USER blocks cartridge data command %h", slot);
        word_in("R"); deselect();
        word_in('h53); word_in(0); deselect();
        repeat (16) @(negedge clk);
        if (!dut.reset || bus[37] || dut.cart_service_busy || writes != prev)
            $fatal(1, "cartridge ran under USER reset %h", slot);
        uio = 1;
        word_in(1); word_in(0); deselect();
        transfer(slot, 0, 1);
    endtask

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

    task automatic status128(input bit [127:0] value);
        uio = 1;
        word_in('h1e);
        for (int i = 0; i < 8; i++) word_in(value[16*i +: 16]);
        deselect();
    endtask

    task automatic status(input bit [63:0] value);
        status128({64'd0, value});
    endtask

    task automatic ps2_bytes(input bit [7:0] b0, input bit has_b1 = 0, input bit [7:0] b1 = 0);
        uio = 1;
        word_in('h05);
        word_in({8'd0, b0});
        if (has_b1) word_in({8'd0, b1});
        deselect();
    endtask

    // Core-initiated status publications (F1 tape-sound toggle, CPR/SNA model
    // selection) write all 128 status bits back to Main via UIO_GET_STATUS.
    // Options above bit 63 (RAM expansion) must survive them.
    task automatic status_upper_preserved;
        bit [15:0] hdr;
        bit [127:0] published;
        status128(128'd2 << 66);
        ps2_bytes(8'h11);          // Left Alt down
        ps2_bytes(8'h05);          // F1 down -> toggles status[20]
        ps2_bytes(8'hf0, 1, 8'h05);
        ps2_bytes(8'hf0, 1, 8'h11);
        repeat (16) @(negedge clk);
        uio = 1;
        word_in('h29);             // UIO_GET_STATUS
        hdr = bus[15:0];
        for (int i = 0; i < 8; i++) begin
            word_in(16'd0);
            published[16*i +: 16] = bus[15:0];
        end
        deselect();
        if (hdr[7:4] != 4'hA || hdr[3:0] == 4'd0)
            $fatal(1, "F1 did not publish status_req (hdr=%h)", hdr);
        if (!published[20])
            $fatal(1, "F1 did not toggle tape sound bit 20 (%h)", published[63:0]);
        if (published[67:66] != 2'd2)
            $fatal(1, "status publication changed RAM expansion");
    endtask

    task automatic notice(input int expected);
        uio = 1;
        word_in('h36);
        if (bus[15:0] != expected[15:0]) $fatal(1, "notice %d expected %d", bus[15:0], expected);
        deselect();
    endtask

    // A zero-byte BANKABLE ROM establishes Plus routing without a
    // payload stall. The seventeenth GRRO exceeds the group table.
    task automatic oversized_cro;
        word_in('h55); word_in('h48); deselect();
        word_in('h53); word_in('hff); deselect();
        word_in('h54);
        four("RIFF"); length_le(4 + 17*8 + 28); four("CRO ");
        four("GRRO"); length_le(28);
        four("ROM "); length_le(20);
        four("RPHY"); length_le(4); length_le(0);
        four("RDT "); length_le(0);
        repeat (16) begin
            four("GRRO"); length_le(0);
        end
        deselect();
        word_in('h53); word_in(0); deselect();
        repeat (16) @(negedge clk);
        notice(11);
        notice(0);
    endtask

    // Follow Main through hps_io, including a status echo after the bytes
    // but before stop. The picker crosses a 16-bit status word boundary.
    localparam bit [63:0] PLUS = 64'd2 << 33;
    localparam bit [63:0] SLOT = PLUS | (64'd13 << 45);
    task automatic board_file(input int size, input bit echo, input int expected);
        int prev;
        prev = writes;
        status(SLOT);
        word_in('h55); word_in(7); deselect();
        word_in('h56); word_in(".R"); word_in("OM"); deselect();
        word_in('h53); word_in('hff); deselect();
        word_in('h54);
        for (int i = 0; i < size; i++) begin
            if (bus[37]) $fatal(1, "stalled before byte %d", i);
            word_in(i[15:0]);
            @(negedge clk);
            if (i+1 < size) repeat (24) begin
                if (!bus[37]) break;
                @(negedge clk);
            end
        end
        deselect();
        if (echo) status(PLUS);
        // Do not wait for the last byte. Exercise EOF during retirement.
        word_in('h53); word_in(0); deselect();
        repeat (32) begin
            if (bus[37] && !dut.reset) $fatal(1, "board write escaped reset");
            @(negedge clk);
        end
        if (dut.reset || writes-prev != (size > 16384 ? 16384 : size))
            $fatal(1, "board size %d physical count %d", size, writes-prev);
        if (size && (bank != 1 || addr != 'h1b4000 + (writes-prev-1)))
            $fatal(1, "board file wrote %d:%h", bank, addr);
        notice(expected);
    endtask

    // Save snapshot as Main sees it. The CPU stub never fetches, so supply the
    // instruction boundary. Capture, stream, DDR3 port and hps_io are real.
    localparam bit [63:0] CPC464 = 64'd2 << 4;
    localparam bit [15:0] SNA_REQUEST = {8'd6, 8'd1}; // upload index of the SNA slot, pending
    localparam bit [28:0] SLOT_WORD = 29'h07C0_0000;  // 0x3E000000 in 64-bit words
    bit [63:0] slot_gen, slot_len;
    int slot_writes;
    always @(posedge clk) if (dut.DDRAM_WE && !dut.DDRAM_BUSY) begin
        slot_writes++;
        if (dut.DDRAM_ADDR == SLOT_WORD) slot_gen = dut.DDRAM_DIN;
        if (dut.DDRAM_ADDR == SLOT_WORD + 1) slot_len = dut.DDRAM_DIN;
    end

    task automatic upload_request(input bit [15:0] expected, input string when_read);
        uio = 1;
        word_in('h3c);             // UIO_CHK_UPLOAD
        if (bus[15:0] != expected)
            $fatal(1, "upload request %h expected %h %s", bus[15:0], expected, when_read);
        deselect();
    endtask

    task automatic press_save;
        status(CPC464 | (64'd1 << 38));
        status(CPC464);
    endtask

    task automatic start_save;
        press_save();
        force dut.m1 = 1'b0;
        repeat (4) @(negedge clk);
        force dut.m1 = 1'b1;
        force dut.cpu_insn_start = 1'b1;
        for (int i = 0; i < 4096 && slot_gen != '1; i++) @(negedge clk);
        force dut.cpu_insn_start = 1'b0;
        if (slot_gen != '1) $fatal(1, "save did not start");
    endtask

    task automatic finish_save(input bit [63:0] generation, input bit polling = 1);
        int polls;
        // Main polls on every pass of its loop, including during the save.
        while (slot_gen == '1) begin
            if (polling) upload_request(0, "before the file was complete");
            repeat (500) @(negedge clk);
            if (++polls > 20000) $fatal(1, "save did not finish");
        end
        if (slot_gen != generation || slot_len != 64'h4040)
            $fatal(1, "slot generation %h length %h", slot_gen, slot_len);
    endtask

    task automatic snapshot_requests;
        int prev;
        status(CPC464 | 1);
        status(CPC464);
        notice(8); // left by the Plus reset above
        upload_request(0, "before any save");

        // The Dandanator attached above excludes saving.
        press_save();
        notice(2);
        upload_request(0, "after a refused save");
        status(CPC464 | (64'd1 << 32));
        status(CPC464);
        if (slot_writes != 0) $fatal(1, "a refused save wrote to DDR3");

        start_save();
        finish_save(1);
        upload_request(SNA_REQUEST, "after a save");
        upload_request(0, "after Main read the request");
        notice(1); // for a Main that does not read requests
        notice(0);

        // A Main that does not read requests leaves one pending, not two.
        slot_gen = 0;
        start_save();
        finish_save(2, 0);
        slot_gen = 0;
        start_save();
        finish_save(3, 0);
        upload_request(SNA_REQUEST, "after two saves");
        upload_request(0, "after one read for two saves");
        notice(1);

        // A second press before the instruction boundary cancels.
        prev = slot_writes;
        press_save();
        press_save();
        notice(3);
        upload_request(0, "after a cancelled save");
        if (slot_writes != prev) $fatal(1, "a cancelled save wrote to DDR3");

        // Reset part way through leaves an invalid slot and asks for nothing.
        start_save();
        repeat (20000) @(negedge clk);
        status(CPC464 | 1);
        status(CPC464);
        repeat (20000) @(negedge clk);
        if (slot_gen != '1) $fatal(1, "aborted save published a file");
        upload_request(0, "after an aborted save");
        notice(0);
        release dut.m1;
        release dut.cpu_insn_start;
    endtask

    task automatic board_uploads;
        status(SLOT | 1);
        status(SLOT);
        notice(8); // no cartridge on this reset
        board_file(0, 0, 0);
        board_file(16384, 1, 0);
        if (!dut.plus_rom_board.fitted[13]) $fatal(1, "status echo redirected the upload");
        board_file(0, 0, 0);
        if (!dut.plus_rom_board.fitted[13]) $fatal(1, "empty replacement removed the ROM");
        board_file(17, 0, 9);
        if (dut.plus_rom_board.fitted[13]) $fatal(1, "short replacement published");
        board_file(16385, 0, 9);
        if (dut.plus_rom_board.fitted[13]) $fatal(1, "long replacement published");
        board_file(16384, 0, 0);
        if (!dut.plus_rom_board.fitted[13] || payload != 'hff) $fatal(1, "last byte lost");
        status(SLOT | (64'd1 << 41));
        if (!dut.reset || dut.plus_rom_board.fitted[13]) $fatal(1, "clear failed");
        status(SLOT);
        if (dut.reset) $fatal(1, "clear held reset");
    endtask

    initial begin
        repeat (16) @(negedge clk);
        first_byte(0);
        first_byte(0, 0);
        first_byte(0, 1);
        // An early firmware transfer can complete before Main sends status.
        // Its EOF must not release the machine or the first reset notice.
        if (!dut.reset || !dut.reset_apply || bus[37])
            $fatal(1, "firmware EOF released startup or blocked Main");
        status(PLUS | 1);
        status(PLUS);
        if (dut.reset || dut.plus_model != 2) $fatal(1, "Plus startup failed");
        notice(0);
        status(1);
        status(0);
        tape_relock();
        if (failures != 0) $fatal(1, "%d startup failures", failures);
        for (int slot = 0; slot <= 'h88; slot++) begin
            if (!(slot inside {0, 4, 5, 8, 9, 'h48, 'h88})) continue;
            transfer(slot[15:0], 0, 1);
            transfer(slot[15:0], 'h2000000, 0);
            transfer(slot[15:0], 'h4000000, 0);
            transfer(slot[15:0], 0, 1);
        end
        oversized_cro();
        buffered_set(2);
        buffered_set('h48);
        held_user_cart(8);
        held_user_cart('h48);
        held_user_cart('h88);
        board_uploads();
        status_upper_preserved();
        snapshot_requests();
        $display("PASS snapshot upload requests, Plus board uploads and clear, tape relock and firmware, tape, Dandanator, slot ROM, CPR, CRO and XPR host address boundaries");
        $finish;
    end
endmodule
