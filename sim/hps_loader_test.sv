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

    int bytes_seen, tape_writes, dan_writes, failures;
    bit [26:0] last_addr;
    always @(posedge clk) begin
        if (dut.ioctl_wr) begin
            bytes_seen++;
            last_addr = dut.ioctl_addr;
        end
        if (dut.tape_wr && dut.tape_wr_ack) tape_writes++;
        if (dut.ce_ref && dut.boot_wr && dut.romdl_wait && dut.boot_bank == 3)
            dan_writes++;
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

    task automatic transfer(input bit [15:0] slot, input bit [26:0] offset, input bit accept);
        int before_bytes, before_tape, before_dan;
        before_bytes = bytes_seen;
        before_tape = tape_writes;
        before_dan = dan_writes;
        word_in('h55); word_in(slot); deselect(); // FIO_FILE_INDEX
        word_in('h53); word_in(1);                // FIO_FILE_TX with start address
        word_in(offset[15:0]); word_in({5'd0, offset[26:16]}); deselect();
        word_in('h54); word_in('ha5); deselect(); // FIO_FILE_TX_DAT
        repeat (64) @(negedge clk);
        if (bytes_seen != before_bytes + 1 || last_addr != offset || bus[37])
            $fatal(1, "host failed to deliver %h or stalled", offset);
        if (tape_writes - before_tape != int'(accept && slot == 4) ||
            dan_writes - before_dan != int'(accept && slot == 5)) begin
            $display("FAIL slot %d offset %h tape writes %d boot writes %d",
                     slot, offset, tape_writes - before_tape, dan_writes - before_dan);
            failures++;
        end
        word_in('h53); word_in(0); deselect();
        repeat (16) @(negedge clk);
    endtask

    initial begin
        repeat (512) @(negedge clk);
        for (int slot = 4; slot <= 5; slot++) begin
            transfer(slot[15:0], 0, 1);
            transfer(slot[15:0], 'h2000000, 0);
            transfer(slot[15:0], 'h4000000, 0);
            transfer(slot[15:0], 1, 1);
        end
        if (failures) $fatal(1, "%d incorrect writes", failures);
        $display("PASS tape and Dandanator host address boundaries");
        $finish;
    end
endmodule
