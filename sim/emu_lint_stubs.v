// Interfaces for non-Verilog and vendor leaves when elaborating emu.
// The constant outputs only provide drivers for lint.
module pll(input refclk, rst, output outclk_0, locked);
assign outclk_0 = refclk;
assign locked = 1'b1;
endmodule

module altddio_out #(
    parameter extend_oe_disable = "OFF",
    parameter intended_device_family = "Cyclone V",
    parameter invert_output = "OFF",
    parameter lpm_hint = "UNUSED",
    parameter lpm_type = "altddio_out",
    parameter oe_reg = "UNREGISTERED",
    parameter power_up_high = "OFF",
    parameter width = 1
) (
    input [width-1:0] datain_h, datain_l,
    input outclock, aclr, aset, oe, outclocken, sclr, sset,
    output [width-1:0] dataout
);
assign dataout = outclock ? datain_h : datain_l;
endmodule

module tzxplayer #(
    parameter integer TZX_MS = 64000,
    parameter integer NORMAL_PILOT_LEN = 2168,
    parameter integer NORMAL_SYNC1_LEN = 667,
    parameter integer NORMAL_SYNC2_LEN = 735,
    parameter integer NORMAL_ZERO_LEN = 855,
    parameter integer NORMAL_ONE_LEN = 1710,
    parameter integer HEADER_PILOT_PULSES = 8063,
    parameter integer NORMAL_PILOT_PULSES = 3223
) (
    input clk, ce, restart_tape, tzx_ack, cass_motor,
    input [7:0] host_tap_in,
    output tzx_req, loop_start, loop_next, stop, stop48k, cass_read, cass_running
);
`ifdef TZX_NETLIST
tzxplayer_netlist player (
    .clk(clk), .ce(ce), .restart_tape(restart_tape), .tzx_ack(tzx_ack),
    .cass_motor(cass_motor), .host_tap_in(host_tap_in), .tzx_req(tzx_req),
    .cass_read(cass_read), .cass_running(cass_running), .loop_start(loop_start),
    .loop_next(loop_next), .stop(stop), .stop48k(stop48k)
);
`else
assign {tzx_req, loop_start, loop_next, stop, stop48k, cass_read, cass_running} = 7'b0;
`endif
endmodule

module z80ctc_top(
    input clock, clock_ena, reset,
    input [7:0] din, cpu_din,
    input [1:0] cs,
    input ce_n, m1_n, iorq_n, rd_n, trg0, trg1, trg2, trg3,
    output [7:0] dout,
    output int_n, to0, to1, to2
);
assign dout = 8'hff;
assign {int_n, to0, to1, to2} = 4'b1000;
endmodule

// VHDL port lookup ignores case. Match the spelling used at the emu port.
`ifndef DANDANATOR_NETLIST
module CPC_Dandanator(
    input Button, Button2, nRomEn, nM1, nMreq, nWr, nRd, clk, ceP, ceN,
    input Rdy, A15, A14, A13, CHG_Txd, nRst, EXP,
    input [7:0] DataBusIn,
    output [7:0] DataBusOut,
    output nNMI, Romdis, Ramdis, nEp_Ce, nEp_Wr, CHG_Rxd,
    output [4:0] Ep_A18_14
);
assign DataBusOut = 8'hff;
assign Ep_A18_14 = 5'd0;
assign {nNMI, Romdis, Ramdis, nEp_Ce, nEp_Wr, CHG_Rxd} = 6'b100111;
endmodule
`endif
