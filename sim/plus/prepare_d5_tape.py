"""Attach the real player and the production Fast gate to an isolated D5 top."""
from pathlib import Path
import re
import sys

source, destination = map(Path, sys.argv[1:])
top = source.read_text()
production = (Path(__file__).resolve().parents[2] / 'Amstrad.sv').read_text()
gate = re.search(r'\.no_wait\((.*)\),', production)
if not gate:
    raise SystemExit('Cannot locate production no_wait gate')

# Only the metadata parser runs. Pilot and pulse lengths are unused.
player = """
    wire tape_motor = d5_tape_motor;
    wire tape_running, tape_req, tape_ack, tape_bit;
    wire [7:0] tape_data;
    reg last_ack;
    reg [22:0] play_addr;
    always @(posedge clk) begin
        last_ack <= tape_ack;
        if (sys_reset) play_addr <= 0;
        else if (last_ack != tape_ack) play_addr <= play_addr + 1'd1;
    end
    tzxplayer player (
        .clk(clk), .ce(1'b1), .restart_tape(sys_reset),
        .host_tap_in(tape_data), .tzx_req(tape_req), .tzx_ack(tape_ack),
        .cass_read(tape_bit), .cass_motor(tape_motor), .cass_running(tape_running)
    );
    assign playing = tape_running;
    assign tape_bytes = play_addr;
    assign redirect = mb.dma_sound.sar_store[0] && mb.dma_sound.sar_window[0]
                      && !mb.dma_sound.exec_now[0];
    assign sar_low = mb.dma_sar0_lo;
    assign execute = mb.dma_sound.exec_now[0] && !mb.dma_sound.hsync_rising;
    assign dma_int = mb.dma_int_set[0];
"""
for key, replacement in [
    ('input d5_tape_in,', '''output playing, output [22:0] tape_bytes, output fast,
    output redirect, output [7:0] sar_low, output execute, output dma_int,'''),
    ('sdram sdram_inst (', player + '    sdram sdram_inst ('),
    (".tape_addr(23'd0)", '.tape_addr(play_addr)'),
    ('.tape_dout()', '.tape_dout(tape_data)'),
    (".tape_rd(1'b0)", '.tape_rd(tape_req ^ tape_ack)'),
    ('.tape_rd_ack()', '.tape_rd_ack(tape_ack)'),
    ('.tape_in(d5_tape_in)', '.tape_in(tape_bit)'),
    ('input d5_fast,', ''),
    (".no_wait(d5_fast)", '.no_wait(fast)'),
]:
    if top.count(key) != 1:
        raise SystemExit(f'D5 fixture changed at {key}')
    top = top.replace(key, replacement)
fast = gate[1].replace('status[6]', "1'b1")
destination.write_text(top.replace('endmodule', f'assign fast = {fast};\nendmodule', 1))
