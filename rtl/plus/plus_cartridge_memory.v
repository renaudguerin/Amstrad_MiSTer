// Amstrad Plus cartridge image memory service.
//
// The primary 512 KiB slot starts at bank 3, 0x080000. The alternate starts
// at bank 0, 0x280000, above classic CRO staging and below the upper ROMs.
// Each image has fifteen extension regions (see region_location).
// At begin, load_is_cro selects packed groups or absolute CPR/XPR pages.
// A CRO payload belongs to group count - 1. Its parser supplies the live
// group count and the final GNUM/GMSK tables at commit.
// CRO and XPR assert load_preserve to stage writes in the inactive slot.
// Only commit publishes that slot. CPR replaces the current slot in place.
// CLEAR_BYTES shortens the clear sequence in deterministic simulations.
//
// cold_reset is deliberately a machine reset, not a power-on reset: it cancels
// transient loader/CPU activity but preserves image_valid and SDRAM contents.
// detach invalidates either slot without scrubbing SDRAM.
// load_ready is a one-cycle completion pulse for an accepted write.
// Dropping cpu_valid cancels the CPU request. An SDRAM read already in flight
// is held until acknowledged and then discarded, without a cpu_ready pulse.
// Raising cpu_valid again is a new request.
// Simultaneous controls have a fixed priority: detach > load_abort >
// cold_reset > load_begin > load_commit. Every asserted control is consumed
// even when a higher one wins, so a held input cannot take effect later.

module plus_cartridge_memory #(
	parameter [19:0] CLEAR_BYTES = 20'd524288
)
(
	input             clk,
	input             cold_reset,
	input             detach,

	input             load_begin,
	input             load_preserve,
	input             load_is_cro,
	input       [4:0] load_group_count,
	input     [511:0] load_group_numbers,
	input     [303:0] load_group_masks, // sampled with load_commit
	input             load_commit,
	input             load_abort,
	input             load_valid,
	input      [8:0]  load_page,
	input      [13:0] load_offset,
	input      [7:0]  load_data,
	output reg        load_ready,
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
	output            extended_block,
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
reg  [15:0] image_selectable;
reg [127:0] image_group_ids;
reg [18:0] image_group_mask [0:15];
integer group_index;

// Each 8 MiB image spans two banks (primary 3/2, alternate 0/1).
// In each bank the upper seven regions follow the tape or classic ROMs.
// The first region fits below the tape in bank 3, and above the classic
// staging area in the other banks. See the memory map in sdram.v.
function [5:0] region_location;
	input alternate;
	input [3:0] region;
	reg [1:0] bank;
	begin
		bank = {~alternate, ~alternate ^ region[3]};
		region_location = {bank, region[2:0] != 0 ? {1'b1, region[2:0]} :
		                         bank == 2'd3 ? PRIMARY_REGION : 4'h5};
	end
endfunction

wire [4:0] groups_to_clear = load_cro ?
                            ((load_group_count != 5'd0) ? load_group_count : 5'd1) :
                            (load_valid ? ({1'b0, load_page[8:5]} + 5'd1) : 5'd1);
reg  [4:0] groups_cleared;
wire [5:0] clear_location = region_location(load_slot, groups_cleared[3:0]);
// CRO integration guide §§5.1–5.2: pack groups in file order. Only
// actual payload writes extend the image. Each opened group reserves a
// further 32 cleared pages, so its entire window fits even if it has holes
// or no payload. A base is at most 15*32 pages, and a page at most 511.
// Flat CPR/XPR ignores packed load_base and addresses load_page directly.
reg [8:0] load_base [0:15];
reg [8:0] image_base [0:15];
reg [9:0] next_base;
wire [8:0] write_page = load_cro ?
                        (load_base[groups_cleared[3:0] - 4'd1] + {4'd0, load_page[4:0]}) :
                        load_page;
wire [5:0] write_location = region_location(load_slot, write_page[8:5]);

// §5.1: prefer the full GNUM zero, otherwise boot the first group.
// This affects the initial window only, not first-group family routing.
reg [3:0] boot_group;
integer boot;
always @(*) begin
	boot_group = 4'd0;
	for (boot = 1; boot < 16; boot = boot + 1)
		if (load_cro && boot < load_group_count && load_group_numbers[32*boot +: 32] == 0)
			boot_group = boot[3:0];
end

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

// CRO command protocol (CRO integration guide §5.3; CPCSyntaxError is a second
// implementation). The protocol uses the raw address, and GMSK applies only to
// SDRAM reads.
localparam [2:0] CRO_IDLE   = 3'd0;
localparam [2:0] CRO_ARMED  = 3'd1;
localparam [2:0] CRO_CMD    = 3'd2;
localparam [2:0] CRO_SELECT = 3'd3;
localparam [2:0] CRO_ID     = 3'd4;
localparam [2:0] CRO_STATUS = 3'd5;

reg  [2:0] cro_state;
reg        cro_unknown_id;
reg  [7:0] active_id;
reg  [8:0] active_base;
reg [18:0] active_mask;
reg [18:0] request_cpu_addr;
wire [18:0] cpu_addr = {cpu_page, cpu_offset};

reg        select_prepared;
reg        select_found;
reg  [8:0] select_base;
reg [18:0] select_mask;
reg        group_found;
reg  [3:0] group_match;
integer entry;
always @(*) begin
	group_found = 1'b0;
	group_match = 4'd0;
	for (entry = 0; entry < 16; entry = entry + 1)
		if (image_selectable[entry] &&
		    image_group_ids[8*entry +: 8] == cpu_offset[7:0]) begin
			group_found = 1'b1;
			group_match = entry[3:0];
		end
end

wire [8:0] read_base = select_prepared ? select_base : active_base;
wire [18:0] read_mask = select_prepared ? select_mask : active_mask;
wire [8:0] read_page = read_base + {4'd0, cpu_page & read_mask[18:14]};
wire [5:0] read_location = region_location(image_slot, read_page[8:5]);

wire detach_event = detach && !detach_consumed;
wire abort_event  = load_abort && !abort_consumed && !detach;
wire begin_event  = load_begin && !begin_consumed && !cold_reset &&
	                  !load_abort && !detach;
wire commit_event = load_commit && !commit_consumed && !load_begin &&
	                  !cold_reset && !load_abort && !detach;
// Every control but commit ends the load and any request in progress.
wire cancel = detach_event || abort_event || cold_reset || begin_event;

assign busy = load_active;
assign extended_block = image_valid && !image_cro && (active_base != 9'd0);

// Quartus maps these synthesizable initial values to FPGA power-up state.
// cold_reset intentionally does not restore image_valid to this value.
initial begin
	load_ready      = 1'b0;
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
	groups_cleared  = 5'd0;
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
	image_selectable    = 16'd0;
	image_group_ids     = 128'd0;
	for (group_index = 0; group_index < 16; group_index = group_index + 1)
		image_group_mask[group_index] = 19'd0;
	cro_state           = CRO_IDLE;
	cro_unknown_id      = 1'b0;
	active_id           = 8'd0;
	active_base         = 9'd0;
	active_mask         = 19'h7FFFF;
	request_cpu_addr    = 19'd0;
	select_prepared     = 1'b0;
	select_found        = 1'b0;
	select_base         = 9'd0;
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
	if (!cpu_valid || cancel)
		select_prepared <= 1'b0;
	if (!cpu_valid)
		cpu_consumed <= 1'b0;
	// Consume every asserted control, including controls hidden by a
	// simultaneous higher-priority operation.  Deassertion rearms it.
	begin_consumed  <= load_begin;
	commit_consumed <= load_commit;
	abort_consumed  <= load_abort;
	detach_consumed <= detach;

	// Control operations have priority over an acknowledgement in the same
	// cycle. The physical request is still held until acknowledged, and its
	// result is then discarded.
	if (cancel) begin
		load_active     <= begin_event;
		clear_index     <= 19'd0;
		commit_pending  <= 1'b0;
		load_consumed   <= load_valid;
		// A CPU cycle held during a new load is deferred, not consumed. It is
		// repeated against the new image after publication.
		cpu_consumed    <= cpu_valid && !begin_event;
		mem_req         <= mem_req && !mem_ack;
		discard_request <= mem_req && !mem_ack;

		if (detach_event)
			image_valid <= 1'b0;
		else if (abort_event) begin
			// An inactive-slot load has no effect on the published cartridge.
			if (!load_active || load_slot == image_slot) image_valid <= 1'b0;
		end
		else begin
			// A download holds the CPU in reset without cold_reset. On
			// either reset, start flat cartridges in block 0. Keep a CRO's
			// mapping as CPCSyntaxError does, but discard any pending reply.
			cro_state      <= CRO_IDLE;
			cro_unknown_id <= 1'b0;
			if (!image_cro)
				active_base <= 9'd0;
			if (begin_event) begin
				load_slot      <= image_slot ^ (load_preserve && image_valid);
				load_cro       <= load_is_cro;
				groups_cleared <= 5'd0;
				next_base      <= 10'd0;
				if (!load_preserve) image_valid <= 1'b0;
			end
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
								groups_cleared <= groups_cleared + 5'd1;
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
							// Only completed logical reads advance the protocol
							// or switch extended flat blocks.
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
											active_base     <= select_base;
											active_mask     <= select_mask;
										end
									end
									default: ;
								endcase
							end
							else if ((request_cpu_addr[18:4] == 15'h03FF) &&
							         image_selectable[~request_cpu_addr[3:0]]) begin
								// MODEL LIMIT [CART-XPR]: page 0 reads at &3FFF
								// minus a fitted block number switch blocks
								// after returning the old byte.
								active_base <= {~request_cpu_addr[3:0], 5'd0};
							end
						end

						default: begin
						end
					endcase
				end
			end
			else if ((request_kind == REQUEST_CPU) && !cpu_valid) begin
				// The MMU ended or timed out the bus cycle. Hold the SDRAM
				// request until it is acknowledged, but do not pass its result
				// on through cpu_ready.
				discard_request <= 1'b1;
			end
		end
		else if (load_active) begin
			if (groups_cleared < groups_to_clear) begin
				// Clearing precedes the first accepted byte of each group.
				load_base[groups_cleared[3:0]] <= next_base[8:0];
				request_kind <= REQUEST_CLEAR;
				mem_req      <= 1'b1;
				mem_write    <= 1'b1;
				mem_bank     <= clear_location[5:4];
				mem_addr     <= {clear_location[3:0], clear_index};
				mem_wdata    <= 8'h00;
			end
			else if (load_valid && !load_consumed) begin
				if ({1'b0, write_page} >= next_base)
					next_base <= {1'b0, write_page} + 10'd1;
				load_consumed <= 1'b1;
				request_kind  <= REQUEST_LOAD;
				mem_req       <= 1'b1;
				mem_write     <= 1'b1;
				mem_bank      <= write_location[5:4];
				mem_addr      <= {write_location[3:0], write_page[4:0], load_offset};
				mem_wdata     <= load_data;
			end
			else if (commit_pending) begin
				image_valid    <= 1'b1;
				image_slot     <= load_slot;
				image_cro           <= load_cro;
				// CRO selects byte-sized GNUMs but reports even a larger
				// boot GNUM's low byte. Flat images select cleared blocks.
				for (group_index = 0; group_index < 16; group_index = group_index + 1) begin
					image_selectable[group_index] <= load_cro ?
						(group_index < load_group_count &&
						 load_group_numbers[32*group_index + 8 +: 24] == 24'd0) :
						(group_index < groups_cleared);
					image_group_ids[8*group_index +: 8] <= load_group_numbers[32*group_index +: 8];
					image_base[group_index] <= load_base[group_index];
					image_group_mask[group_index] <= load_group_masks[19*group_index +: 19];
				end
				cro_state           <= CRO_IDLE;
				cro_unknown_id      <= 1'b0;
				active_id           <= load_group_numbers[32*boot_group +: 8];
				active_base         <= load_cro ? load_base[boot_group] : 9'd0;
				active_mask         <= load_cro ? load_group_masks[19*boot_group +: 19] : 19'h7FFFF;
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
				select_base     <= group_found ? image_base[group_match] : active_base;
				select_mask     <= group_found ? image_group_mask[group_match] : active_mask;
			end
			else begin
				cpu_consumed    <= 1'b1;
				request_cpu_addr <= cpu_addr;
				request_kind    <= REQUEST_CPU;
				mem_req         <= 1'b1;
				mem_write       <= 1'b0;
				mem_bank        <= read_location[5:4];
				mem_addr        <= {read_location[3:0], read_page[4:0], cpu_offset & read_mask[13:0]};
				mem_wdata       <= 8'h00;
			end
		end
	end
end

// A grant only describes the physical request it arrived with. Any control
// operation, completion, cancellation or discard of an older request clears
// it, so a stale admission can never release a newer CPU cycle.
always @(posedge clk) begin
	if (cancel || !mem_req || mem_ack || (request_kind != REQUEST_CPU) ||
	    discard_request || !cpu_valid)
		cpu_granted <= 1'b0;
	else if (mem_grant)
		cpu_granted <= 1'b1;
end

endmodule
