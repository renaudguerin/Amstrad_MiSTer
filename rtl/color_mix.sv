//
//
// Copyright (c) 2018 Sorgelig
//
// This program is GPL v2+ Licensed.
//
//
////////////////////////////////////////////////////////////////////////////////////////////////////////

module color_mix
(
	input            clk_vid,
	input            ce_pix,
	input      [2:0] mix,

	input      [1:0] R_in,
	input      [1:0] G_in,
	input      [1:0] B_in,
	input            HSync_in,
	input            VSync_in,
	input            HBlank_in,
	input            VBlank_in,

	output reg [7:0] R_out,
	output reg [7:0] G_out,
	output reg [7:0] B_out,
	output reg       HSync_out,
	output reg       VSync_out,
	output reg       HBlank_out,
	output reg       VBlank_out
);

// Every DAC palette entry is constant. Evaluate the monitor arithmetic on
// the entry itself so the selected pixel reaches the output register through
// a lookup, with no multiplier on the video path.
//
// Monochrome intensity follows the CPC luminance order rather than the
// colour entry: L = 9*G + 3*R + B with each gun at Gate Array level 0, 1 or
// 2, so the 27 hardware colours appear in firmware ink order (ink n has
// L = n) and intensity = round(255*L/26). This is the usual emulator model
// of the GT-64/GT-65 green monitor, not a measured phosphor response.
function automatic [39:0] monitor_entry(input [23:0] rgb, input integer r, g, b);
    integer level;
    reg [7:0] intensity;
    begin
        level = (255 * (9 * g + 3 * r + b) + 13) / 26;
        intensity = level[7:0];
        monitor_entry = {rgb, intensity, intensity - {2'b00, intensity[7:2]}};
    end
endfunction

reg [39:0] entry;
wire [23:0] rgb = entry[39:16];
wire [7:0] intensity = entry[15:8];
wire [7:0] amber_green = entry[7:0];

// https://www.grimware.org/doku.php/documentations/devices/gatearray
always @(*) begin
	casex ({ mix[0], R_in, G_in, B_in })
	// GA palette
	7'b0_00_00_00: entry = monitor_entry(24'h000201, 0, 0, 0);
	7'b0_00_00_01: entry = monitor_entry(24'h00026B, 0, 0, 1);
	7'b0_00_00_10: entry = monitor_entry(24'h0C02F4, 0, 0, 2);
	7'b0_X1_00_00: entry = monitor_entry(24'h6C0201, 1, 0, 0);
	7'b0_X1_00_X1: entry = monitor_entry(24'h690268, 1, 0, 1);
	7'b0_X1_00_10: entry = monitor_entry(24'h6C02F2, 1, 0, 2);
	7'b0_10_00_00: entry = monitor_entry(24'hF30506, 2, 0, 0);
	7'b0_10_00_X1: entry = monitor_entry(24'hF00268, 2, 0, 1);
	7'b0_10_00_10: entry = monitor_entry(24'hF302F4, 2, 0, 2);
	7'b0_00_X1_00: entry = monitor_entry(24'h027801, 0, 1, 0);
	7'b0_00_X1_X1: entry = monitor_entry(24'h007868, 0, 1, 1);
	7'b0_00_X1_10: entry = monitor_entry(24'h0C7BF4, 0, 1, 2);
	7'b0_X1_X1_00: entry = monitor_entry(24'h6E7B01, 1, 1, 0);
	7'b0_X1_X1_X1: entry = monitor_entry(24'h6E7D6B, 1, 1, 1);
	7'b0_X1_X1_10: entry = monitor_entry(24'h6E7BF6, 1, 1, 2);
	7'b0_10_X1_00: entry = monitor_entry(24'hF37D0D, 2, 1, 0);
	7'b0_10_X1_X1: entry = monitor_entry(24'hF37D6B, 2, 1, 1);
	7'b0_10_X1_10: entry = monitor_entry(24'hFA80F9, 2, 1, 2);
	7'b0_00_10_00: entry = monitor_entry(24'h02F001, 0, 2, 0);
	7'b0_00_10_X1: entry = monitor_entry(24'h00F36B, 0, 2, 1);
	7'b0_00_10_10: entry = monitor_entry(24'h0FF3F2, 0, 2, 2);
	7'b0_X1_10_00: entry = monitor_entry(24'h71F504, 1, 2, 0);
	7'b0_X1_10_X1: entry = monitor_entry(24'h71F36B, 1, 2, 1);
	7'b0_X1_10_10: entry = monitor_entry(24'h71F3F4, 1, 2, 2);
	7'b0_10_10_00: entry = monitor_entry(24'hF3F30D, 2, 2, 0);
	7'b0_10_10_X1: entry = monitor_entry(24'hF3F36D, 2, 2, 1);
	7'b0_10_10_10: entry = monitor_entry(24'hFFF3F9, 2, 2, 2);
	// ASIC palette
	7'b1_00_00_00: entry = monitor_entry(24'h020702, 0, 0, 0);
	7'b1_00_00_01: entry = monitor_entry(24'h050663, 0, 0, 1);
	7'b1_00_00_10: entry = monitor_entry(24'h0507f1, 0, 0, 2);
	7'b1_X1_00_00: entry = monitor_entry(24'h670600, 1, 0, 0);
	7'b1_X1_00_X1: entry = monitor_entry(24'h680764, 1, 0, 1);
	7'b1_X1_00_10: entry = monitor_entry(24'h6807F1, 1, 0, 2);
	7'b1_10_00_00: entry = monitor_entry(24'hFD0704, 2, 0, 0);
	7'b1_10_00_X1: entry = monitor_entry(24'hFF0764, 2, 0, 1);
	7'b1_10_00_10: entry = monitor_entry(24'hFD07F2, 2, 0, 2);
	7'b1_00_X1_00: entry = monitor_entry(24'h046703, 0, 1, 0);
	7'b1_00_X1_X1: entry = monitor_entry(24'h046764, 0, 1, 1);
	7'b1_00_X1_10: entry = monitor_entry(24'h0567F1, 0, 1, 2);
	7'b1_X1_X1_00: entry = monitor_entry(24'h686704, 1, 1, 0);
	7'b1_X1_X1_X1: entry = monitor_entry(24'h686764, 1, 1, 1);
	7'b1_X1_X1_10: entry = monitor_entry(24'h6867F1, 1, 1, 2);
	7'b1_10_X1_00: entry = monitor_entry(24'hFD6704, 2, 1, 0);
	7'b1_10_X1_X1: entry = monitor_entry(24'hFD6763, 2, 1, 1);
	7'b1_10_X1_10: entry = monitor_entry(24'hFD67F1, 2, 1, 2);
	7'b1_00_10_00: entry = monitor_entry(24'h04F502, 0, 2, 0);
	7'b1_00_10_X1: entry = monitor_entry(24'h04F562, 0, 2, 1);
	7'b1_00_10_10: entry = monitor_entry(24'h04F5F1, 0, 2, 2);
	7'b1_X1_10_00: entry = monitor_entry(24'h68F500, 1, 2, 0);
	7'b1_X1_10_X1: entry = monitor_entry(24'h68F564, 1, 2, 1);
	7'b1_X1_10_10: entry = monitor_entry(24'h68F5F1, 1, 2, 2);
	7'b1_10_10_00: entry = monitor_entry(24'hFEF504, 2, 2, 0);
	7'b1_10_10_X1: entry = monitor_entry(24'hFDF563, 2, 2, 1);
	7'b1_10_10_10: entry = monitor_entry(24'hFDF5F0, 2, 2, 2);

	default: entry = 40'd0; //invalid
	endcase
end

always @(posedge clk_vid) begin
	if(ce_pix) begin
		{R_out, G_out, B_out} <= 0;

		case(mix)
			0,
			1: {R_out, G_out, B_out} <= rgb;                              // color
			2: {       G_out       } <= {          intensity            }; // green
			3: {R_out, G_out       } <= {intensity, amber_green}; // amber
			4: {       G_out, B_out} <= {          intensity, intensity  }; // cyan
			5: {R_out, G_out, B_out} <= {intensity, intensity, intensity  }; // gray
		endcase

		HSync_out  <= HSync_in;
		VSync_out  <= VSync_in;
		HBlank_out <= HBlank_in;
		VBlank_out <= VBlank_in;
	end
end

endmodule
