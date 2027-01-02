// SPDX-License-Identifier: GPL-2.0-or-later
module rom_presence_map (
    input clk,
    input mark,
    input [1:0] write_bank,
    input [7:0] write_slot,
    input [1:0] read_bank,
    input lookup,
    input [7:0] read_slot,
    input [15:0] rom_set_upper,
    output present
);

// Bank 3 belongs to the Dandanator and stays empty. Warm reset preserves
// all downloads. A simultaneous mark and lookup sees the old bit.
reg loaded [0:127];
integer i;
initial begin
    for (i = 0; i < 128; i = i + 1) loaded[i] = 1'b0;
end

reg loaded_q, set_q;
always @(posedge clk) begin
    if (mark && write_bank != 2'd3 && write_slot[7:5] == 0)
        loaded[{write_bank, write_slot[4:0]}] <= 1'b1;
    if (lookup) begin
        loaded_q <= read_slot[7:5] == 0 && loaded[{read_bank, read_slot[4:0]}];
        set_q <= read_slot[7:4] == 0 && rom_set_upper[read_slot[3:0]];
    end
end

assign present = loaded_q | set_q;

endmodule
