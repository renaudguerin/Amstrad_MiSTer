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

    initial begin
        repeat (512) @(negedge clk);
        for (int slot = 0; slot <= 'h48; slot++) begin
            if (!(slot inside {0, 4, 5, 8, 9, 'h48})) continue;
            transfer(slot[15:0], 0, 1);
            transfer(slot[15:0], 'h2000000, 0);
            transfer(slot[15:0], 'h4000000, 0);
            transfer(slot[15:0], 0, 1);
        end
        $display("PASS firmware, tape, Dandanator, slot ROM, CPR and CRO host address boundaries");
        $finish;
    end
endmodule
