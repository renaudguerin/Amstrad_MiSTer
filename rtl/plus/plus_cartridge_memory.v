// Amstrad Plus cartridge image memory service.
//
// The primary 512 KiB slot starts at bank 3, 0x080000. The alternate starts
// at bank 0, 0x280000, above classic CRO staging and below the upper ROMs.
// Each has seven associated extension slots for CRO (see group_location).
// load_preserve at begin identifies a CRO. Its parser supplies the live
// group count (including the most recently opened group), and the final
// GNUM/GMSK tables at commit. A held payload belongs to count - 1.
// A preserving load writes the inactive slot while an image is published.
// Commit switches the published slot; abort and reset discard staged data.
// A legacy CPR load invalidates and replaces the current slot in place.
// CLEAR_BYTES shortens the clear sequence in deterministic simulations.
//
// cold_reset is deliberately a machine reset, not a power-on reset: it cancels
// transient loader/CPU activity but preserves image_valid and SDRAM contents.
// detach invalidates either slot without scrubbing SDRAM.
// load_ready is a one-cycle completion pulse for both accepted writes and
// consumed address rejections.  A rejection produces no backend request and
// makes load_error sticky until load_begin, load_abort, detach, or cold_reset;
// an errored session cannot be committed.
// Dropping cpu_valid cancels that logical CPU request. Any physical SDRAM read
// already in flight is held until acknowledgement and discarded; cpu_ready is
// never pulsed for it. A later asserted cpu_valid is a fresh request.
// Simultaneous controls have explicit dominance:
// detach > load_abort > cold_reset > load_begin > load_commit.  Every asserted
// control is consumed even when a higher-priority control wins, so a held
// lower-priority input cannot take effect on a later cycle.

module plus_cartridge_memory #(
	parameter [19:0] CLEAR_BYTES = 20'd524288
)
(
	input             clk,
	input             cold_reset,
	input             detach,

	input             load_begin,
	input             load_preserve,
	input       [3:0] load_group_count,
	input     [255:0] load_group_numbers,
	input     [151:0] load_group_masks, // sampled with load_commit
	input             load_commit,
	input             load_abort,
	input             load_valid,
	input      [5:0]  load_page,
	input      [14:0] load_offset,
	input      [7:0]  load_data,
	output reg        load_ready,
	output reg        load_error,
	output reg        load_published, // one-cycle pulse on publication

	input             cpu_valid,
	input      [4:0]  cpu_page,
	input      [13:0] cpu_offset,
	output reg        cpu_ready,
	output reg [7:0]  cpu_data,
	// The SDRAM has admitted the current CPU read, so cpu_ready follows after
	// a fixed delay (see plus_mmu). Held until completion or cancellation.
	output reg        cpu_granted,

	output reg        image_valid,
	output            busy,

	output reg        mem_req,
	output reg        mem_write,
	output reg [1:0]  mem_bank,
	output reg [22:0] mem_addr,
	output reg [7:0]  mem_wdata,
	input             mem_ack,
	input             mem_grant,
	input      [7:0]  mem_rdata
);

localparam [3:0] PRIMARY_REGION   = 4'h1; // 0x080000 >> 19
localparam [19:0] CLEAR_LAST_EXT = CLEAR_BYTES - 20'd1;

localparam [1:0] REQUEST_CLEAR = 2'd0;
localparam [1:0] REQUEST_LOAD  = 2'd1;
localparam [1:0] REQUEST_CPU   = 2'd2;

reg        load_active;
reg        image_slot;
reg        load_slot;
reg        load_cro;
reg        image_cro;
reg  [3:0] image_group_count;
reg [255:0] image_group_numbers;
reg [151:0] image_group_masks;

// Physical bank and 512 KiB region number. Group 0 shares the legacy CPR
// slot. Bank 3 follows tape; alternate slots follow the RAM address space.
function [5:0] group_location;
	input alternate;
	input [2:0] group;
	begin
		if (group == 0)
			group_location = alternate ? {2'd0, 4'h5} : {2'd3, PRIMARY_REGION};
		else if (!alternate)
			group_location = {2'd3, 1'b1, group}; // 0x480000 through 0x7FFFFF
		else if (group < 3'd4)
			group_location = {2'd1, 4'd3 + {1'b0, group}};
		else if (group == 3'd4)
			group_location = {2'd0, 4'h6}; // bank 1 at 0x3FC000 holds MF2
		else
			group_location = {2'd2, {1'b0, group} - 4'd1};
	end
endfunction

wire [3:0] groups_to_clear = (load_cro && load_group_count != 0) ?
                            load_group_count : 4'd1;
reg  [3:0] groups_cleared;
wire [5:0] clear_location = group_location(load_slot, groups_cleared[2:0]);
wire [5:0] write_location = group_location(load_slot, load_cro ?
                                           load_group_count[2:0] - 3'd1 : 3'd0);
reg [18:0] clear_index;
reg        commit_pending;

reg [1:0] request_kind;
reg       discard_request;

reg load_consumed;
reg cpu_consumed;
reg begin_consumed;
reg commit_consumed;
reg abort_consumed;
reg detach_consumed;

// CRO integration guide §5.3 and CPCSyntaxError memory.cpp:276-291.
// Use the raw address for the protocol and apply GMSK only to SDRAM reads.
localparam [2:0] CRO_IDLE   = 3'd0;
localparam [2:0] CRO_ARMED  = 3'd1;
localparam [2:0] CRO_CMD    = 3'd2;
localparam [2:0] CRO_SELECT = 3'd3;
localparam [2:0] CRO_ID     = 3'd4;
localparam [2:0] CRO_STATUS = 3'd5;

reg  [2:0] cro_state;
reg        cro_unknown_id;
reg  [7:0] active_id;
reg  [5:0] active_location;
reg [18:0] active_mask;
reg [18:0] request_cpu_addr;
wire [18:0] cpu_addr = {cpu_page, cpu_offset};

reg        select_prepared;
reg        select_found;
reg  [5:0] select_location;
reg [18:0] select_mask;
reg        group_found;
reg  [2:0] group_match;
integer entry;
always @(*) begin
	group_found = 1'b0;
	group_match = 3'd0;
	for (entry = 0; entry < 8; entry = entry + 1)
		if (entry < image_group_count &&
		    image_group_numbers[32*entry +: 32] == {24'd0, cpu_offset[7:0]}) begin
			group_found = 1'b1;
			group_match = entry[2:0];
		end
end

wire [5:0] read_location = select_prepared ? select_location : active_location;
wire [18:0] read_mask = select_prepared ? select_mask : active_mask;

wire detach_event = detach && !detach_consumed;
wire abort_event  = load_abort && !abort_consumed && !detach;
wire begin_event  = load_begin && !begin_consumed && !cold_reset &&
	                  !load_abort && !detach;
wire commit_event = load_commit && !commit_consumed && !load_begin &&
	                  !cold_reset && !load_abort && !detach;

assign busy = load_active;

// Quartus maps these synthesizable initial values to FPGA power-up state.
// cold_reset intentionally does not restore image_valid to this value.
initial begin
	load_ready      = 1'b0;
	load_error      = 1'b0;
	load_published  = 1'b0;
	cpu_ready       = 1'b0;
	cpu_granted     = 1'b0;
	cpu_data        = 8'hFF;
	image_valid     = 1'b0;
	mem_req         = 1'b0;
	mem_write       = 1'b0;
	mem_bank        = 2'b11;
	mem_addr        = {PRIMARY_REGION, 19'd0};
	mem_wdata       = 8'h00;
	load_active     = 1'b0;
	image_slot      = 1'b0;
	load_slot       = 1'b0;
	groups_cleared  = 4'd0;
	clear_index     = 19'd0;
	commit_pending  = 1'b0;
	request_kind    = REQUEST_CLEAR;
	discard_request = 1'b0;
	load_consumed   = 1'b0;
	cpu_consumed    = 1'b0;
	begin_consumed  = 1'b0;
	commit_consumed = 1'b0;
	abort_consumed  = 1'b0;
	detach_consumed = 1'b0;
	load_cro            = 1'b0;
	image_cro           = 1'b0;
	image_group_count   = 4'd0;
	image_group_numbers = 256'd0;
	image_group_masks   = 152'd0;
	cro_state           = CRO_IDLE;
	cro_unknown_id      = 1'b0;
	active_id           = 8'd0;
	active_location     = {2'd3, PRIMARY_REGION};
	active_mask         = 19'h7FFFF;
	request_cpu_addr    = 19'd0;
	select_prepared     = 1'b0;
	select_found        = 1'b0;
	select_location     = 6'd0;
	select_mask         = 19'd0;
end

// synthesis translate_off
initial begin
	if ((CLEAR_BYTES < 20'd1) || (CLEAR_BYTES > 20'd524288)) begin
		$display("ERROR: CLEAR_BYTES must be in the range 1..524288");
		$finish;
	end
end
// synthesis translate_on

always @(posedge clk) begin
	// Completion signals are single-cycle pulses.  A valid held high is
	// consumed only once and must be released before another request.
	load_ready <= 1'b0;
	load_published <= 1'b0;
	cpu_ready  <= 1'b0;

	if (!load_valid)
		load_consumed <= 1'b0;
	if (!cpu_valid || detach_event || abort_event || cold_reset || begin_event)
		select_prepared <= 1'b0;
	if (!cpu_valid)
		cpu_consumed <= 1'b0;
	// Consume every asserted control, including controls hidden by a
	// simultaneous higher-priority operation.  Deassertion rearms it.
	begin_consumed  <= load_begin;
	commit_consumed <= load_commit;
	abort_consumed  <= load_abort;
	detach_consumed <= detach;

	// Control operations outrank an acknowledgement in the same cycle.  The
	// physical request is nevertheless held until acknowledged; its logical
	// completion is discarded after the control operation invalidates it.
	if (detach_event) begin
		image_valid     <= 1'b0;
		load_active     <= 1'b0;
		clear_index     <= 19'd0;
		commit_pending  <= 1'b0;
		load_error      <= 1'b0;
		load_consumed   <= load_valid;
		cpu_consumed    <= cpu_valid;
		if (mem_req && !mem_ack)
			discard_request <= 1'b1;
		else begin
			mem_req <= 1'b0;
			discard_request <= 1'b0;
		end
	end
	else if (abort_event) begin
		// An inactive-slot load has no effect on the published cartridge.
		if (!load_active || load_slot == image_slot) image_valid <= 1'b0;
		load_active    <= 1'b0;
		clear_index    <= 19'd0;
		commit_pending <= 1'b0;
		load_error     <= 1'b0;
		load_consumed  <= load_valid;
		cpu_consumed   <= cpu_valid;
		if (mem_req && !mem_ack)
			discard_request <= 1'b1;
		else begin
			mem_req <= 1'b0;
			discard_request <= 1'b0;
		end
	end
	else if (cold_reset) begin
		// CPCSyntaxError emulator.cpp:1880 calls GXMemory::reset
		// (memory.cpp:38-47), which clears contact/transfer/status but
		// preserves the selected CRO mapping. A new commit starts at group 0.
		cro_state       <= CRO_IDLE;
		cro_unknown_id  <= 1'b0;
		load_active     <= 1'b0;
		clear_index     <= 19'd0;
		commit_pending  <= 1'b0;
		load_error      <= 1'b0;
		load_consumed   <= load_valid;
		cpu_consumed    <= cpu_valid;
		if (mem_req && !mem_ack)
			discard_request <= 1'b1;
		else begin
			mem_req <= 1'b0;
			discard_request <= 1'b0;
		end
	end
	else if (begin_event) begin
		// A download holds the machine in reset without cold_reset
		// (Amstrad.sv reset_base excludes cart_download). Clear the protocol
		// as that reset would, so a refused load cannot leave a pending
		// reply or a stale status for the first boot fetches.
		cro_state      <= CRO_IDLE;
		cro_unknown_id <= 1'b0;
		load_slot      <= image_slot ^ (load_preserve && image_valid);
		if (!load_preserve) image_valid <= 1'b0;
		load_active    <= 1'b1;
		load_cro       <= load_preserve;
		groups_cleared <= 4'd0;
		clear_index    <= 19'd0;
		commit_pending <= 1'b0;
		load_error     <= 1'b0;
		load_consumed  <= load_valid;
		// A CPU cycle held through the load is deferred, not consumed: after
		// atomic publication it must be replayed against the new image.
		cpu_consumed   <= 1'b0;
		if (mem_req && !mem_ack)
			discard_request <= 1'b1;
		else begin
			mem_req <= 1'b0;
			discard_request <= 1'b0;
		end
	end
	else begin
		if (commit_event) begin
			if (load_active)
				commit_pending <= 1'b1;
		end

		if (mem_req) begin
			if (mem_ack) begin
				mem_req <= 1'b0;
				if (discard_request ||
				    ((request_kind == REQUEST_CPU) && !cpu_valid)) begin
					discard_request <= 1'b0;
				end
				else begin
					case (request_kind)
						REQUEST_CLEAR: begin
							if (clear_index == CLEAR_LAST_EXT[18:0]) begin
								groups_cleared <= groups_cleared + 4'd1;
								clear_index <= 19'd0;
							end
							else begin
								clear_index <= clear_index + 19'd1;
								mem_req   <= 1'b1;
								mem_write <= 1'b1;
								mem_bank  <= clear_location[5:4];
								mem_addr  <= {clear_location[3:0], clear_index + 19'd1};
								mem_wdata <= 8'h00;
							end
						end

						REQUEST_LOAD: begin
							load_ready <= 1'b1;
						end

						REQUEST_CPU: begin
							cpu_ready <= 1'b1;
							cpu_data  <= mem_rdata;
							// Only completed logical reads advance the protocol.
							if (image_cro) begin
								case (cro_state)
									CRO_IDLE, CRO_ARMED: begin
										if (request_cpu_addr == 19'h0133C)
											cro_state <= CRO_ARMED;
										else if (cro_state == CRO_ARMED && request_cpu_addr == 19'h025C4)
											cro_state <= CRO_CMD;
										else cro_state <= CRO_IDLE;
									end
									CRO_CMD: begin
										case (request_cpu_addr)
											19'h00010: cro_state <= CRO_SELECT;
											19'h00011: cro_state <= CRO_ID;
											default:   cro_state <= CRO_IDLE;
										endcase
									end
									CRO_SELECT: begin
										cro_state <= CRO_IDLE;
										cro_unknown_id <= !select_found;
										select_prepared <= 1'b0;
										if (select_found) begin
											active_id       <= request_cpu_addr[7:0];
											active_location <= select_location;
											active_mask     <= select_mask;
										end
									end
									default: ;
								endcase
							end
						end

						default: begin
						end
					endcase
				end
			end
			else if ((request_kind == REQUEST_CPU) && !cpu_valid) begin
				// The MMU ended or timed out the logical bus cycle. Keep the
				// physical request stable until SDRAM acknowledges it, but do
				// not let that old completion escape through cpu_ready.
				discard_request <= 1'b1;
			end
		end
		else if (load_active) begin
			if (groups_cleared < groups_to_clear) begin
				request_kind <= REQUEST_CLEAR;
				mem_req      <= 1'b1;
				mem_write    <= 1'b1;
				mem_bank     <= clear_location[5:4];
				mem_addr     <= {clear_location[3:0], clear_index};
				mem_wdata    <= 8'h00;
			end
			else if (load_valid && !load_consumed) begin
				load_consumed <= 1'b1;
				// Reject before truncating either address field.  The error is
				// sticky for this load and makes commit fail closed.
				if (load_page[5] || load_offset[14]) begin
					load_ready <= 1'b1;
					load_error <= 1'b1;
				end
				else begin
					request_kind <= REQUEST_LOAD;
					mem_req      <= 1'b1;
					mem_write    <= 1'b1;
					mem_bank     <= write_location[5:4];
					mem_addr     <= {write_location[3:0], load_page[4:0],
					                 load_offset[13:0]};
					mem_wdata    <= load_data;
				end
			end
			else if (commit_pending && !load_error) begin
				image_valid    <= 1'b1;
				image_slot     <= load_slot;
				image_cro           <= load_cro;
				image_group_count   <= load_group_count;
				image_group_numbers <= load_group_numbers;
				image_group_masks   <= load_group_masks;
				cro_state           <= CRO_IDLE;
				cro_unknown_id      <= 1'b0;
				active_id           <= load_group_numbers[7:0];
				active_location     <= group_location(load_slot, 3'd0);
				active_mask         <= load_cro ? load_group_masks[18:0] : 19'h7FFFF;
				load_published <= 1'b1;
				load_active    <= 1'b0;
				commit_pending <= 1'b0;
			end
		end
		else if (cpu_valid && !cpu_consumed) begin
			if (!image_valid) begin
				cpu_consumed <= 1'b1;
				cpu_ready <= 1'b1;
				cpu_data  <= 8'hFF;
			end
			else if (image_cro && (cro_state == CRO_ID || cro_state == CRO_STATUS)) begin
				cpu_consumed <= 1'b1;
				cpu_ready <= 1'b1;
				cpu_data  <= (cro_state == CRO_ID) ? active_id : {7'd0, cro_unknown_id};
				cro_state <= (cro_state == CRO_ID) ? CRO_STATUS : CRO_IDLE;
			end
			else if (image_cro && cro_state == CRO_SELECT && !select_prepared) begin
				// Resolve the GNUM one cycle before launching the read. The
				// parameter returns a byte from the prospective group, but the
				// mapping changes only if that logical read completes.
				select_prepared <= 1'b1;
				select_found    <= group_found;
				select_location <= group_found ? group_location(image_slot, group_match) : active_location;
				select_mask     <= group_found ? image_group_masks[19*group_match +: 19] : active_mask;
			end
			else begin
				cpu_consumed    <= 1'b1;
				request_cpu_addr <= cpu_addr;
				request_kind    <= REQUEST_CPU;
				mem_req         <= 1'b1;
				mem_write       <= 1'b0;
				mem_bank        <= read_location[5:4];
				mem_addr        <= {read_location[3:0], cpu_addr & read_mask};
				mem_wdata       <= 8'h00;
			end
		end
	end
end

// A grant only describes the physical request it arrived with. Any control
// operation, completion, cancellation or discard of an older request clears
// it, so a stale admission can never release a newer CPU cycle.
always @(posedge clk) begin
	if (detach_event || abort_event || cold_reset || begin_event ||
	    !mem_req || mem_ack || (request_kind != REQUEST_CPU) ||
	    discard_request || !cpu_valid)
		cpu_granted <= 1'b0;
	else if (mem_grant)
		cpu_granted <= 1'b1;
end

endmodule
