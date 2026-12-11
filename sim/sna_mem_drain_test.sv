// Drive the real emu at the hps_io boundary. Observe retirement at the SDRAM port.
module sna_mem_drain_test;
    timeunit 1ns;
    timeprecision 1ns;

    bit clk_sys;
    always #1 clk_sys = !clk_sys;
    bit ioctl_download, ioctl_wr;
    bit [7:0] ioctl_dout;
    bit [24:0] ioctl_addr;
    bit [63:0] status;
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
    int failures, starts, loads, prepares;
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
        if (dut.ce_ref && dut.boot_wr && dut.romdl_wait) begin
            check(dut.sna_owner_reset_hold && dut.sdram.we,
                  "snapshot lost the boot write port before retire");
            writes.push_back({dut.sdram.bank, dut.sdram.addr, dut.sdram.din});
        end
        if (dut.sna_cpc_plus_wr) begin
            check(dut.sna_cpc_plus_data == plus_bytes[7:0], "CPC+ payload lost or reordered");
            plus_bytes++;
        end
        if (dut.sna_apply_cnt == 3'd5) prepares++;
        if (dut.sna_start) begin
            starts++;
            start_bank = dut.mem_bank;
        end
        if (dut.sna_load) loads++;
        if (dut.sna_start || dut.sna_load || dut.sna_apply_cnt == 3'd5)
            check(!dut.romdl_wait && !dut.boot_wr && (writes == expected),
                  "restore started before expected RAM writes retired");
    end

    task automatic upload_begin(input bit [7:0] version = 3, machine = 0, size_kb = 0);
        writes.delete();
        expected.delete();
        starts = 0;
        loads = 0;
        prepares = 0;
        plus_bytes = 0;
        ioctl_download = 1;
        ioctl_addr = 0;
        repeat (2) @(negedge clk_sys);
        for (int i = 0; i < 256; i++) begin
            case (i)
                'h10: send(version);
                'h24: send('h80); // PC in RAM
                'h6b: send(size_kb);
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
        repeat (512) @(negedge clk_sys);
        check(!dut.ioctl_wait && !dut.sna_owner_reset_hold && !dut.sna_busy,
              {label, " releases host wait and owner reset"});
        check(writes == expected, {label, " commits expected bytes to the expected bank"});
        check((prepares == int'(apply)) && (starts == int'(apply)) && (loads == int'(apply)),
              {label, " applies only a complete snapshot"});
        $display("%s writes=%0d prepare/start/load=%0d/%0d/%0d reset=%b wait=%b",
                 label, writes.size(), prepares, starts, loads, dut.sna_owner_reset_hold, dut.ioctl_wait);
    endtask

    task automatic valid_final_run;
        upload_begin();
        mem_header("1", 5);
        send('he5);
        send(0);
        send('he5);
        send(4);
        send('h51);
        expected.push_back({2'd0, 23'h030000, 8'he5});
        for (int i = 1; i <= 4; i++)
            expected.push_back({2'd0, 23'h030000 + 23'(i), 8'h51});
        check(dut.ioctl_wait && writes.size() == 1, "EOF arrives during the final MEM1 drain");
        expect_idle("complete MEM1 final run", 1);
    endtask

    initial begin
        repeat (2) @(negedge clk_sys);
        status[5:4] = 2;
        RESET = 1;
        repeat (2) @(negedge clk_sys);
        RESET = 0;
        valid_final_run();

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
        // The following sprite payload fills the CPC+ FIFO under host load.
        upload_begin();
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

        if (failures != 0)
            $fatal(1, "Snapshot MEM drain had %0d failing checks", failures);
        $display("PASS snapshot MEM drain, malformed-token rejection and re-upload");
        $finish;
    end
endmodule
