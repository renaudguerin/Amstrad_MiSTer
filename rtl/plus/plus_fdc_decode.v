// Shared classic/Plus FDC port decoder.
//
// Classic CPC: A10, A8 and A7 select the FDC, and A9 and A4-A1 are ignored
// (CPC I/O port allocation). The caller uses A0 only for reads; either write
// alias reaches the uPD765 data register.
//
// The 6128 Plus firmware also uses the aliases &FADD and &FBDF, which have
// A7=1. The Plus decode therefore checks A9, and A4 to keep PlayCity and the
// Kempston mouse off the uPD765.
module plus_fdc_decode
(
	/* verilator lint_off UNUSEDSIGNAL */
	input  [15:0] addr,
	/* verilator lint_on UNUSEDSIGNAL */
	input         plus_mode,
	input         plus_has_fdc,
	input         fdc_disabled,
	output        motor_sel,
	output        u765_sel
);

	wire fdc_present = !plus_mode | plus_has_fdc;

	// Classic CPC: A10=0, A8 selects motor/uPD765, A7=0.  A9 and A4-A1
	// are not decoded (the uPD765's A0 input is wired separately).
	wire classic_motor_sel = !addr[10] & !addr[8] & !addr[7];
	wire classic_u765_sel  = !addr[10] &  addr[8] & !addr[7];

	// Plus 6128: preserve the firmware aliases &FA7E/&FADD and
	// &FB7E/&FB7F/&FBDF while isolating &F8xx/&F9xx and the Kempston mouse.
	wire plus_motor_sel = !addr[10] & addr[9] & !addr[8];
	wire plus_u765_sel  = !addr[10] & addr[9] & addr[8] & addr[4];

	assign motor_sel = fdc_present & (plus_mode ? plus_motor_sel : classic_motor_sel);
	assign u765_sel  = fdc_present & ~fdc_disabled & (plus_mode ? plus_u765_sel : classic_u765_sel);

endmodule
