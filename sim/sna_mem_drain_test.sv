// Drive the real emu at the hps_io boundary. Observe retirement at the SDRAM port.
module sna_mem_drain_test;
    timeunit 1ns;
    timeprecision 1ns;

    bit clk_sys;
    always #1 clk_sys = !clk_sys;
    bit ioctl_download, ioctl_wr;
    bit [7:0] ioctl_dout;
    bit [26:0] ioctl_addr;
    bit [127:0] status;
    bit RESET;
    emu dut (.CLK_50M(clk_sys), .RESET(RESET));
    initial begin
        force dut.ioctl_index = 8'd6;
        force dut.ioctl_wr = ioctl_wr;
        force dut.ioctl_download = ioctl_download;
        force dut.ioctl_addr = ioctl_addr;
        force dut.ioctl_dout = ioctl_dout;
        force dut.status = status;
    end

    bit [1:0] start_bank;
    bit character_since_reset;
    int failures, loads, prepares;
    int plus_bytes;
    typedef struct packed {
        logic [1:0] bank;
        logic [22:0] addr;
        logic [7:0] data;
    } write_t;
    write_t writes[$];
    write_t expected[$];

    task automatic check(input bit condition, input string message);
        if (!condition) begin
            $display("FAIL %s", message);
            failures++;
        end
    endtask

    always @(posedge clk_sys) begin
        if (dut.reset) character_since_reset <= 0;
        else if (dut.cclk_en_n) character_since_reset <= 1;

        if (dut.ce_ref && dut.boot_wr && dut.romdl_wait) begin
            check(dut.sna_owner_reset_hold && dut.sdram.we,
                  "snapshot lost the boot write port before retire");
            writes.push_back({dut.sdram.bank, dut.sdram.addr, dut.sdram.din});
        end
        if (dut.sna_cpc_plus_wr) begin
            check(dut.sna_cpc_plus_data == plus_bytes[7:0], "CPC+ payload lost or reordered");
            plus_bytes++;
        end
        if (dut.sna_prepare) prepares++;
        if (dut.sna_load) begin
            // GA-BLANK-RELEASE. Legacy snapshots leave the HS divider
            // running. It must not advance a character before apply.
            if (!dut.sna_v3)
                check(!dut.reset && dut.cclk_en_n && !character_since_reset,
                      "legacy snapshot missed the first character edge after reset");
            loads++;
            start_bank = dut.mem_bank;
        end
        if (dut.sna_load || dut.sna_prepare)
            check(!dut.romdl_wait && !dut.boot_wr && (writes == expected),
                  "restore started before expected RAM writes retired");
    end

    // Drive the idle CPU stub's bus and check the address presented by the
    // motherboard. Rows list the four 16K blocks, low address first. Blocks
    // 0..3 are base RAM, 4..7 the selected 64K page.
    bit [15:0] cpu_a;
    bit [7:0] cpu_d;
    bit io_write;
    localparam bit [15:0] MAPS [8] = '{
        'h3210, 'h7210, 'h7654, 'h7230, 'h3240, 'h3250, 'h3260, 'h3270
    };

    task automatic apply_menu;
        status[0] = 1;
        repeat (4) @(negedge clk_sys);
        status[0] = 0;
        repeat (4) @(negedge clk_sys);
        check(!dut.status_menumask[7], "reset clears pending hardware changes");
    endtask

    task automatic check_mapping(input int pages);
        // In particular &7FCC and &7FC4 both select block 4 on a stock 6128.
        for (int p = 0; p < 16; p++) begin
            int page;
            page = pages != 0 ? p % pages : 0;
            for (int m = 7; m >= 0; m--) begin
                cpu_a = p < 8 ? 'h7f00 : 'h7e00;
                cpu_d = {2'b11, p[2:0], m[2:0]};
                io_write = 1;
                @(negedge clk_sys);
                io_write = 0;
                for (int w = 0; w < 4; w++) begin
                    int block;
                    block = int'(MAPS[pages != 0 ? m : 0][w*4 +: 4]);
                    if (block >= 4) block += page * 4;
                    cpu_a = {w[1:0], 14'h3fff};
                    @(negedge clk_sys);
                    if (dut.ram_a != 23'h020000 + 23'(block * 16384 + 16383)) begin
                        check(0, $sformatf("%0d pages, port page %0d C%0d window %0d expected block %0d got %h",
                                           pages, p, m, w, block, dut.ram_a));
                        return;
                    end
                end
            end
        end
        $display("PASS RAM maps model=%0d Plus=%0d card=%0d pages=%0d",
                 status[5:4], status[34:33], status[67:66], pages);
    endtask

    task automatic expansion_cases;
        for (int model = 2; model >= 0; model -= 2) begin
            status[5:4] = model[1:0];
            for (int card = 0; card < 4; card++) begin
                status[67:66] = card[1:0];
                apply_menu();
                case (card)
                    0: check_mapping(model == 2 ? 0 : 1);
                    1: begin
                        check_mapping(16);
                        check(dut.save_hw_hdr[('h6b-'h2e)*8 +: 16] == 576,
                              "1M card saves the lower 512K plus base RAM");
                    end
                    2: check_mapping(8);
                    3: check_mapping(1);
                endcase
            end
        end
        // The 64K card reads as None on the 6128. Switch back to a
        // 464 without changing the saved choice and it must still work.
        status[5:4] = 2;
        apply_menu();
        check_mapping(1);
        status[67:66] = 1;
        apply_menu();
        status[67:66] = 2;
        repeat (4) @(negedge clk_sys);
        check(dut.status_menumask[7], "pending RAM change offers reset");
        check_mapping(16);
        apply_menu();
        status[34:33] = 1;
        apply_menu();
        check_mapping(0);
        status[34:33] = 3;
        apply_menu();
        check_mapping(8);
        status[34:33] = 0;
        status[5:4] = 2;
        status[67:66] = 0;
        // v2026.12.06 and v2026.12.09 saved Display here on Plus models.
        for (int display = 1; display < 5; display++) begin
            status[58:56] = display[2:0];
            apply_menu();
            check_mapping(0);
        end
        status[58:56] = 0;
        apply_menu();
    endtask

    task automatic upload_begin(input bit [7:0] version = 3, machine = 0,
                                input bit [15:0] size_kb = 0, input int header_bytes = 256,
                                input bit [7:0] ram_config = 0);
        writes.delete();
        expected.delete();
        loads = 0;
        prepares = 0;
        plus_bytes = 0;
        ioctl_download = 1;
        ioctl_addr = 0;
        repeat (2) @(negedge clk_sys);
        for (int i = 0; i < header_bytes; i++) begin
            case (i)
                'h10: send(version);
                'h24: send('h80); // PC in RAM
                'h41: send(ram_config);
                'h6b: send(size_kb[7:0]);
                'h6c: send(size_kb[15:8]);
                'h6d: send(machine);
                default: send(0);
            endcase
        end
    endtask

    task automatic send(input bit [7:0] value);
        for (int n = 0; dut.ioctl_wait && n < 256; n++)
            @(negedge clk_sys);
        if (dut.ioctl_wait)
            $fatal(1, "host stalled before byte %h at %h", value, ioctl_addr);
        ioctl_dout = value;
        ioctl_wr = 1;
        @(negedge clk_sys);
        ioctl_wr = 0;
        ioctl_addr++;
    endtask

    task automatic mem_header(input bit [7:0] bank, input bit [31:0] len);
        send("M");
        send("E");
        send("M");
        send(bank);
        for (int i = 0; i < 4; i++) send(len[i*8 +: 8]);
    endtask

    task automatic expect_idle(input string label, input bit apply);
        ioctl_download = 0;
        @(negedge clk_sys);
        ioctl_addr = 0; // The host may reuse the bus while the boot port drains.
        repeat (511) @(negedge clk_sys);
        check(!dut.ioctl_wait && !dut.sna_owner_reset_hold && !dut.sna_hold,
              {label, " releases host wait and owner reset"});
        check(writes == expected, {label, " commits expected bytes to the expected bank"});
        check((prepares == int'(apply)) && (loads == int'(apply)),
              {label, " applies only a complete snapshot"});
        $display("%s writes=%0d prepare/load=%0d/%0d reset=%b wait=%b",
                 label, writes.size(), prepares, loads, dut.sna_owner_reset_hold, dut.ioctl_wait);
    endtask

    task automatic fixed_payload(input bit [15:0] size_kb, input int bytes, input bit apply);
        bit [1:0] bank;
        cpu_a = 'h4000;
        bank = size_kb == 128 ? 2 : 0; // A 128K 464 must keep its own firmware.
        upload_begin(3, bank == 2 ? 0 : 2, size_kb, 256, 'h3c);
        for (int i = 0; i < bytes; i++) begin
            bit [7:0] value;
            value = i[7:0] ^ i[23:16];
            send(value);
            if (i < 576*1024)
                expected.push_back({bank, 23'h020000 + 23'(i), value});
        end
        expect_idle($sformatf("standard %0d KiB, %0d bytes sent", size_kb, bytes), apply);
        if (apply && size_kb > 128) begin
            check(dut.ram_a == 'h0a0000, "expanded dump restores C4 page 7");
            check_mapping(8);
        end
        if (apply && size_kb == 128) begin
            check(start_bank == 2 && dut.mem_bank == 2, "128K 464 resumes in bank 2");
            check(dut.ram_a == 'h030000, "restored C4 ignores page bits on a 64K card");
            check_mapping(1);
        end
    endtask

    task automatic expanded_chunks;
        // A zero-length dump with nine compressed chunks in reverse order.
        // MEM9 must be skipped, and MEM1 must not shrink an earlier MEM8.
        for (int model = 2; model >= 0; model -= 2) begin
            status[5:4] = model[1:0];
            apply_menu();
            cpu_a = 'h4000;
            upload_begin(3, 8'(2-model), 0, 256, 'h3c);
            for (int page = 9; page >= 0; page--) begin
                mem_header("0" + page[7:0], 3);
                send('he5); send(4); send(8'h80 + page[7:0]);
                if (page < 9)
                    for (int i = 0; i < 4; i++)
                        expected.push_back({model[1:0], 23'h020000 + 23'(page*65536+i),
                                            8'h80 + page[7:0]});
            end
            expect_idle("MEM9..0", 1);
            check(dut.ram_a == 'h0a0000, "MEM8 restores C4 page 7");
            check_mapping(8);
            apply_menu();
            check_mapping(model == 2 ? 0 : 1);
        end
        status[5:4] = 2;
        apply_menu();
    endtask

    task automatic restored_expansion;
        // Byte 41 selects C4 and page 7. A 464 with no card ignores it,
        // MEM1 on a 664 supplies one page, and a 512K card keeps all eight.
        cpu_a = 'h4000;
        upload_begin(3, 0, 0, 256, 'h3c);
        expect_idle("unexpanded 464 with RAM config", 1);
        check(dut.ram_a == 'h024000, "64K machine keeps base RAM");
        upload_begin(3, 1, 0, 256, 'h3c);
        mem_header("1", 1);
        send('h47);
        expected.push_back({2'd1, 23'h030000, 8'h47});
        expect_idle("664 with MEM1", 1);
        check(start_bank == 1 && dut.mem_bank == 1 && dut.ram_a == 'h030000,
              "664 keeps firmware and gains one banked page");
        check_mapping(1);
        status[67:66] = 2;
        apply_menu();
        check(dut.save_hw_hdr[('h6b-'h2e)*8 +: 16] == 576 &&
              dut.save_hw_hdr[('h6d-'h2e)*8 +: 8] == 0, "expanded 464 saves 576K and type 0");
        cpu_a = 'h4000;
        upload_begin(3, 0, 64, 256, 'h3c);
        for (int i = 0; i < 65536; i++) begin
            send(i[7:0]);
            expected.push_back({2'd2, 23'h020000 + 23'(i), i[7:0]});
        end
        expect_idle("64K 464 with a 512K card", 1);
        check(dut.ram_a == 'h0a0000 && dut.save_rampage_ok &&
              dut.save_hw_hdr[('h41-'h2e)*8 +: 8] == 'h3c,
              "page 7 survives restore and can be saved");
        check_mapping(8);
        status[67:66] = 0;
        apply_menu();
    endtask

    task automatic fixed_boundaries;
        upload_begin(3, 0, 0, 0);
        expect_idle("empty upload", 0);
        upload_begin(3, 0, 0, 255);
        expect_idle("missing last fixed header byte", 0);
        upload_begin();
        expect_idle("complete header with no standard dump", 1);

        fixed_payload(64, 65535, 0);
        fixed_payload(128, 131072, 1);
        fixed_payload(256, 131072, 0);
        fixed_payload(320, 320*1024, 1);
        fixed_payload(577, 577*1024, 1); // discard bytes after page 8
    endtask

    task automatic truncated_chunks;
        upload_begin();
        mem_header("0", 65536);
        send('he5);
        expected.push_back({2'd2, 23'h020000, 8'he5});
        expect_idle("physical EOF in raw MEM0", 0);

        // A complete token may still have pending copies when the file
        // ends short of the declared payload. Retire them without apply.
        upload_begin();
        mem_header("1", 4);
        send('he5); send(3); send('h57);
        for (int i = 0; i < 3; i++)
            expected.push_back({2'd2, 23'h030000 + 23'(i), 8'h57});
        expect_idle("physical EOF between compressed MEM1 tokens", 0);

        upload_begin();
        send("C"); send("P"); send("C"); send("+");
        send('hf8); send(8); send(0); send(0);
        for (int i = 0; i < 8; i++) send(i[7:0]);
        expect_idle("physical EOF in CPC+ sprite data", 0);
        check(plus_bytes == 8 && !dut.plus_sna_busy, "partial CPC+ drained its FIFO");

        upload_begin();
        mem_header("9", 2);
        send(0);
        expect_idle("physical EOF in an unknown chunk", 0);

        upload_begin();
        send("M"); send("E"); send("M");
        expect_idle("physical EOF in a chunk header", 0);

        upload_begin();
        mem_header("9", 1);
        send('he5);
        repeat (8) send(0);
        expect_idle("complete unknown and empty chunks", 1);
    endtask

    task automatic valid_final_run;
        upload_begin();
        mem_header("1", 5);
        send('he5);
        send(0);
        send('he5);
        send(4);
        send('h51);
        expected.push_back({2'd2, 23'h030000, 8'he5});
        for (int i = 1; i <= 4; i++)
            expected.push_back({2'd2, 23'h030000 + 23'(i), 8'h51});
        check(dut.ioctl_wait && writes.size() == 1, "EOF arrives during the final MEM1 drain");
        expect_idle("complete MEM1 final run", 1);
    endtask

    // Data after a v1 or v2 dump cannot make the restore incomplete. AmSpirit
    // v2 files end in private SPRT and SPR2 chunks. In v3 the same partial
    // chunk rejects the image.
    task automatic trailing_data_cases;
        for (int version = 1; version <= 3; version++)
            for (int cut = 0; cut < 3; cut++) begin
                string tail;
                tail = "one trailing byte";
                if (cut == 1) tail = "a truncated SPRT chunk";
                if (cut == 2) tail = "a MEM0 signature in trailing data";
                upload_begin(8'(version), 2, 64);
                for (int i = 0; i < 65536; i++) begin
                    send(i[7:0]);
                    expected.push_back({2'd0, 23'h020000 + 23'(i), i[7:0]});
                end
                if (cut == 0) send('h1a);
                else if (cut == 2) begin
                    // Distinguish ignoring a trailer from merely accepting EOF
                    // after it has already overwritten the fixed RAM image.
                    mem_header("0", 1);
                    send('ha5);
                    if (version == 3) expected.push_back({2'd0, 23'h020000, 8'ha5});
                end else begin
                    send("S"); send("P"); send("R"); send("T");
                    send(16); send(0); send(0); send(0);
                    for (int i = 0; i < 3; i++) send(i[7:0]);
                end
                expect_idle($sformatf("v%0d dump then %s", version, tail), version != 3 || cut == 2);
            end
    endtask

    typedef enum {STANDARD, MEM_RAW, MEM_RLE} format_t;

    task automatic bank_case(input bit [1:0] applied_plus, input bit [7:0] version, machine,
                             input format_t fmt, input bit [1:0] bank);
        string label;
        label = $sformatf("Plus=%0d v%0d type=%0d %s", applied_plus, version, machine, fmt.name());
        status[34:33] = applied_plus;
        RESET = 1;
        repeat (2) @(negedge clk_sys);
        RESET = 0;
        upload_begin(version, machine, fmt == STANDARD ? 64 : 0);
        // Each stream fills exactly 64 KiB. Include an escaped E5, the first
        // byte of each run and the drain of the final run (1 + 4369 * 15).
        if (fmt == MEM_RLE) begin
            mem_header("0", 2 + 4369*3);
            send('he5);
            send(0);
            expected.push_back({bank, 23'h020000, 8'he5});
            for (int i = 0; i < 4369; i++) begin
                send('he5);
                send(15);
                send(i[7:0]);
                for (int j = 1; j <= 15; j++)
                    expected.push_back({bank, 23'h020000 + 23'(i*15+j), i[7:0]});
            end
        end else begin
            if (fmt == MEM_RAW) mem_header("0", 65536);
            for (int i = 0; i < 65536; i++) begin
                send(i[7:0]);
                expected.push_back({bank, 23'h020000 + 23'(i), i[7:0]});
            end
        end
        expect_idle(label, 1);
        check(writes[0].bank == start_bank && writes[$].bank == start_bank,
              {label, " writes and resumes in the same bank"});
        check(dut.plus_model == applied_plus, {label, " preserves applied Plus model"});
        check(start_bank == bank && dut.mem_bank == bank, {label, " selects expected RAM at and after start"});
        $display("  first/last write banks=%0d/%0d start=%0d running=%0d",
                 writes[0].bank, writes[$].bank, start_bank, dut.mem_bank);
    endtask

    task automatic split_bank_cases;
        // MEM1 adds capacity without moving MEM0 or changing firmware.
        cpu_a = 'h4000;
        upload_begin(3, 0, 0, 256, 'h3c);
        mem_header("0", 3);
        send('he5); send(2); send('h7d);
        for (int i = 0; i < 2; i++)
            expected.push_back({2'd2, 23'h020000 + 23'(i), 8'h7d});
        mem_header("1", 1);
        send('ha1);
        expected.push_back({2'd2, 23'h030000, 8'ha1});
        expect_idle("464 MEM0 then MEM1", 1);
        check(start_bank == 2 && dut.mem_bank == 2 && dut.ram_a == 'h030000,
              "MEM1 enables C4 at restore on the original 464");
        check_mapping(1);
        apply_menu();
        check_mapping(0);

        // A late CPC+ would split a 664 dump across banks. Never start the
        // CPC+ parser, which would immediately begin changing ASIC state.
        upload_begin(3, 1, 64);
        for (int i = 0; i < 65536; i++) begin
            send(i[7:0]);
            expected.push_back({2'd1, 23'h020000 + 23'(i), i[7:0]});
        end
        send("C"); send("P"); send("C"); send("+");
        send(1); send(0); send(0); send(0);
        send(0);
        expect_idle("664 standard dump then CPC+", 0);
        check(plus_bytes == 0 && !dut.plus_sna_active, "rejected CPC+ reached the ASIC");

        // With no prior RAM writes a CPC+ chunk can still select bank 0.
        upload_begin();
        send("C"); send("P"); send("C"); send("+");
        send(1); send(0); send(0); send(0);
        send(0);
        mem_header("0", 1);
        send('hab);
        expected.push_back({2'd0, 23'h020000, 8'hab});
        expect_idle("CPC+ before MEM0", 1);
        check(start_bank == 0 && dut.mem_bank == 0, "CPC+ retains bank 0 at resume");

        // MEM1 first keeps bank 2 on the 464. A 6128 or running Plus uses bank 0.
        for (int i = 0; i < 3; i++) begin
            bit [1:0] bank;
            bank = i == 0 ? 2 : 0;
            status[34:33] = i == 2 ? 2 : 0;
            RESET = 1;
            repeat (2) @(negedge clk_sys);
            RESET = 0;
            upload_begin(3, i == 1 ? 2 : 0);
            for (int j = 0; j < 2; j++) begin
                bit upper;
                upper = (i == 0) ^ j[0];
                mem_header(upper ? "1" : "0", 1);
                send(j[7:0]);
                expected.push_back({bank, 6'd1, upper, 16'd0, j[7:0]});
            end
            expect_idle($sformatf("single-bank MEM pair case %0d", i), 1);
            check(start_bank == bank && dut.mem_bank == bank, "MEM bank retained at resume");
        end
    endtask

    task automatic interrupted_restore;
        // The menu reset changes the physical RAM bank from 2 to 0.
        // The host can still present the rest of the original 464 image.
        status[34:33] = 0;
        status[0] = 1;
        repeat (8) @(negedge clk_sys);
        status[0] = 0;
        upload_begin(3, 0, 64);
        for (int i = 0; i < 32768; i++) begin
            send(i[7:0]);
            expected.push_back({2'd2, 23'h020000 + 23'(i), i[7:0]});
        end
        status[34:33] = 2;
        status[0] = 1;
        repeat (8) @(negedge clk_sys);
        status[0] = 0;
        for (int i = 32768; i < 65536; i++) send(i[7:0]);
        expect_idle("model reset during standard RAM", 0);
        check(dut.plus_model == 2, "reset applied the new Plus model");

        // Only the first byte of this run has reached the writer.
        upload_begin();
        mem_header("1", 3);
        send('he5);
        send(255);
        send('h67);
        expected.push_back({2'd0, 23'h030000, 8'h67});
        status[34:33] = 0;
        status[0] = 1;
        expect_idle("reset at EOF with MEM1 copies outstanding", 0);
        status[0] = 0;

        // With no RAM payload, EOF and one drain clock arm a 6128+
        // selection. Reset on the consuming edge must keep Plus Off.
        upload_begin(3, 4);
        ioctl_download = 0;
        repeat (2) @(negedge clk_sys);
        check(dut.sna_prepare && dut.plus_model == 0, "Plus selection pending");
        status[0] = 1;
        expect_idle("reset on snapshot model selection", 0);
        check(dut.plus_model == 0, "cancelled snapshot selected Plus");
        status[0] = 0;

        // Interrupt a complete image after preparation, before publication.
        upload_begin(3, 2);
        ioctl_download = 0;
        repeat (64) begin
            @(negedge clk_sys);
            if (dut.sna_hold && !dut.sna_owner_reset_hold) break;
        end
        check(prepares == 1 && !loads && dut.sna_hold && !dut.sna_owner_reset_hold,
              "reached owner reset release before apply");
        status[0] = 1;
        repeat (16) @(negedge clk_sys);
        status[0] = 0;
        repeat (256) @(negedge clk_sys);
        check(!loads && !dut.sna_hold, "late restore after reset");
        valid_final_run();
    endtask

    initial begin
        repeat (2) @(negedge clk_sys);
        status[5:4] = 2;
        status[0] = 1;
        RESET = 1;
        repeat (2) @(negedge clk_sys);
        RESET = 0;
        status[0] = 0;
        repeat (17000) @(negedge clk_sys);
        force dut.motherboard.A = cpu_a;
        force dut.motherboard.D = cpu_d;
        force dut.motherboard.io_wr = io_write;
        force dut.motherboard.romen_n = 1;
        if ($test$plusargs("fixed-dumps")) begin
            fixed_boundaries();
            if (failures != 0) $fatal(1, "Snapshot dump had %0d failing checks", failures);
            $display("PASS snapshot fixed dump boundaries and restored RAM mappings");
            $finish;
        end
        expansion_cases();
        expanded_chunks();
        restored_expansion();
        if (failures != 0) $fatal(1, "RAM expansion checks failed");
        valid_final_run();
        truncated_chunks();

        upload_begin();
        mem_header("0", 3);
        send('h13); // An earlier literal is already written in place.
        send('he5);
        send(4);
        check(!dut.ioctl_wait, "chunk ending after run count must leave host ioctl unblocked");
        expected.push_back({2'd2, 23'h020000, 8'h13});
        expect_idle("declared MEM0 end after count", 0);

        upload_begin();
        mem_header("0", 3);
        send('he5);
        send(4);
        expect_idle("physical EOF after count", 0);

        upload_begin();
        mem_header("0", 1);
        send('he5);
        // Continue to accept transport bytes while discarding this rejected image.
        mem_header("0", 3);
        send('he5);
        send(1);
        send('ha4);
        expect_idle("declared MEM0 end after escape followed by a complete chunk", 0);

        upload_begin();
        mem_header("0", 2);
        send('he5);
        expect_idle("physical EOF after escape", 0);

        valid_final_run();

        // A final run must drain before the next chunk's first name byte.
        // Use a 6128 so the following CPC+ data shares its RAM bank.
        upload_begin(3, 2);
        mem_header("1", 3);
        send('he5);
        send(3);
        send('h7f);
        for (int i = 0; i < 3; i++)
            expected.push_back({2'd0, 23'h030000 + 23'(i), 8'h7f});
        send("C"); send("P"); send("C"); send("+");
        send(16); send(0); send(0); send(0);
        for (int i = 0; i < 16; i++) send(i[7:0]);
        expect_idle("MEM1 run followed by CPC+ sprite data", 1);
        check(plus_bytes == 16 && dut.plus_sna_active && !dut.plus_sna_busy,
              "CPC+ parser received and drained the whole chunk");

        interrupted_restore();
        split_bank_cases();
        trailing_data_cases();
        bank_case(0, 3, 0, STANDARD, 2); // Classic CPC464
        bank_case(0, 3, 1, MEM_RLE, 1);  // Classic CPC664
        bank_case(0, 3, 2, MEM_RAW, 0);  // Classic CPC6128
        bank_case(1, 1, 0, STANDARD, 0); // GX4000
        bank_case(2, 2, 1, STANDARD, 0); // 6128+
        bank_case(3, 3, 0, STANDARD, 0); // 464+
        bank_case(2, 3, 1, MEM_RAW, 0);
        bank_case(3, 3, 0, MEM_RLE, 0);
        bank_case(1, 3, 'hff, MEM_RLE, 0); // Unknown type falls back to the 464 menu
        if (failures != 0)
            $fatal(1, "Snapshot MEM drain had %0d failing checks", failures);
        $display("PASS snapshot RAM banks, MEM drain, malformed-token rejection and re-upload");
        $finish;
    end
endmodule
