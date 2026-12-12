//
// TV80pa - Pseudo-asynchronous Z80 top level wrapper for TV80 core
// Fixture interface for Sorgelig's T80pa.vhd. See B23 for the
// bus cycles checked against the production implementation.
//

`timescale 1ns / 1ps

module T80pa #(
  parameter Mode = 0
) (
  input          reset_n,
  input          clk,
  input          cen_p,
  input          cen_n,
  input          wait_n,
  input          int_n,
  input          nmi_n,
  input          busrq_n,
  output         m1_n,
  output reg     mreq_n,
  output reg     iorq_n,
  output reg     rd_n,
  output reg     wr_n,
  output         rfsh_n,
  output         halt_n,
  output         busak_n,
  input          OUT0,
  output [15:0]  a,
  input  [7:0]   di,
  output [7:0]   do,
  input          R800_mode,
  output [211:0] REG,
  // TV80 commits register writes at different T-states from production T80, so it cannot provide the B18 freeze predicate; B18 capture tests use the GHDL-translated production netlist.
  output         INSN_START,
  output         OPCODE_VALID,
  input          DIRSet,
  input          DIRSetM1, // phased SNA restore uses the production T80pa
  input  [211:0] DIR
);

  wire       intcycle_n;
  reg  [1:0] intcycle_d_n;
  wire       iorq;
  wire       noread;
  wire       write;
  wire       busak;
  reg  [7:0] di_reg;
  wire [2:0] mcycle;
  wire [2:0] tstate;
  reg        cen_pol;
  wire       cen;

  assign INSN_START = 1'b0;
  assign cen = cen_p & ~cen_pol;
  assign busak_n = busak;

  tv80_core #(
    .Mode(Mode),
    .IOWait(1)
  ) u0 (
    .cen(cen),
    .m1_n(m1_n),
    .iorq(iorq),
    .noread(noread),
    .write(write),
    .rfsh_n(rfsh_n),
    .halt_n(halt_n),
    .wait_n(1'b1),
    .int_n(int_n),
    .nmi_n(nmi_n),
    .reset_n(reset_n),
    .busrq_n(busrq_n),
    .busak_n(busak),
    .clk(clk),
    .A(a),
    .DInst(di),    // valid   at beginning of T3 (sampled by the core at T2)
    .DI(di_reg),   // latched at middle    of T3, before the wrapper drops RD
    .DO(do),
    .REG(REG),
    .MC(mcycle),
    .TS(tstate),
    .out0(OUT0),
    .r800_mode(R800_mode),
    .intcycle_n(intcycle_n),
    .opcode_valid(OPCODE_VALID),
    .DIRSet(DIRSet),
    .DIR(DIR)
  );

  always @(posedge clk) begin
    if (!reset_n) begin
      wr_n        <= 1'b1;
      rd_n        <= 1'b1;
      iorq_n      <= 1'b1;
      mreq_n      <= 1'b1;
      intcycle_d_n <= 2'b11;
      di_reg      <= 8'h00;
      cen_pol     <= 1'b0;
    end else if (cen_p && !cen_pol) begin
      cen_pol <= 1'b1;
      if (mcycle == 3'b001) begin
        if (tstate == 3'b010) begin
          iorq_n <= 1'b1;
          mreq_n <= 1'b1;
          rd_n   <= 1'b1;
        end
      end else begin
        if (tstate == 3'b001 && iorq) begin
          wr_n   <= ~write;
          rd_n   <= write;
          iorq_n <= 1'b0;
        end
      end
    end else if (cen_n && cen_pol) begin
      if (tstate == 3'b010) begin
        cen_pol <= ~wait_n;
      end else begin
        cen_pol <= 1'b0;
      end

      if (tstate == 3'b011 && busak) begin
        di_reg <= di;
      end

      // T80pa.vhd shifts IntCycle_n on each M1/T1 negative enable.
      // Only the acknowledge's two automatic waits reach the delayed tap.
      if (mcycle == 3'b001) begin
        if (tstate == 3'b001) begin
          intcycle_d_n <= {intcycle_d_n[0], intcycle_n};
          rd_n   <= ~intcycle_n;
          mreq_n <= ~intcycle_n;
          iorq_n <= intcycle_d_n[1];
        end
        if (tstate == 3'b011) begin
          intcycle_d_n <= 2'b11;
          rd_n   <= 1'b1;
          mreq_n <= 1'b0;
        end
        if (tstate == 3'b100) mreq_n <= 1'b1;
      end else begin
        if (!noread && !iorq) begin
          if (tstate == 3'b001) begin
            rd_n   <= write;
            mreq_n <= 1'b0;
          end
        end
        if (tstate == 3'b010) begin
          wr_n <= ~write;
        end
        if (tstate == 3'b011) begin
          wr_n   <= 1'b1;
          rd_n   <= 1'b1;
          iorq_n <= 1'b1;
          mreq_n <= 1'b1;
        end
      end
    end
  end

endmodule
