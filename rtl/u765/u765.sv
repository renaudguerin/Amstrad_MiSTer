// ====================================================================
//
//  NEC upd765 FDC with EDSK-based floppy drive
//
//  Copyright (C) 2017-2020 Gyorgy Szombathelyi <gyurco@freemail.hu>
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//
//============================================================================
//`define U765_DEBUG 1
//TODO:
//GAP, CRC generation

//for accurate head stepping rate, set CYCLES to cycles/ms
//8MHz = 4000 (default)
//SPECCY_SPEEDLOCK_HACK: auto mess-up weak sector on C0H0S2
module u765 #(parameter CYCLES = 20'd4000, SPECCY_SPEEDLOCK_HACK = 0)
(
	input            clk_sys,   // sys clock
	input            ce,        // chip enable
	input            reset,	    // reset
	input      [1:0] ready,     // disk is inserted in MiST(er)
	input      [1:0] motor,     // drive motor
	input            fast,      // "Fast" mode - immediate seek and sector read/write
	input            a0,
	input            nRD,       // i/o read
	input            nWR,       // i/o write
	input      [7:0] din,       // i/o data in
	output     [7:0] dout,      // i/o data out

	input      [1:0] img_mounted, // signaling that new image has been mounted
	input            img_wp,      // write protect. latched at img_mounted
	input     [31:0] img_size,    // size of image in bytes
	output reg[31:0] sd_lba,
	output reg [1:0] sd_rd,
	output reg [1:0] sd_wr,
	input            sd_ack,
	input      [8:0] sd_buff_addr,
	input      [7:0] sd_buff_dout,
	output     [7:0] sd_buff_din,
	input            sd_buff_wr,

	output     [7:0] snap_pcn_a,
	output     [7:0] snap_pcn_b
);

/* verilator lint_off WIDTH */

//localparam OVERRUN_TIMEOUT = 26'd35000000;
localparam OVERRUN_TIMEOUT = CYCLES;
localparam [19:0] TRACK_TIME = CYCLES*8'd205;
localparam [15:0] SECTOR_EXTRA_DATA_LEN = 61; // everything outside of DATA and GAP3 (SYNC, IDAM, ...)
localparam [15:0] SECTOR_IDAM_POS = 21;
localparam [15:0] SECTOR_IDAM_LENGTH = 9;
localparam [15:0] SECTOR_SYNC1_START = 0;
localparam [15:0] SECTOR_SYNC1_END = SECTOR_SYNC1_START + 8'd12;
localparam [15:0] SECTOR_SYNC2_START = 43;
localparam [15:0] SECTOR_SYNC2_END = SECTOR_SYNC2_START + 8'd12;
localparam [15:0] SECTOR_DATA_START = 60;

localparam UPD765_MAIN_D0B = 0;
localparam UPD765_MAIN_D1B = 1;
localparam UPD765_MAIN_D2B = 2;
localparam UPD765_MAIN_D3B = 3;
localparam UPD765_MAIN_CB  = 4;
localparam UPD765_MAIN_EXM = 5;
localparam UPD765_MAIN_DIO = 6;
localparam UPD765_MAIN_RQM = 7;

localparam [7:3] ST0_READY           = 5'b11000;
localparam [7:3] ST0_NOT_READY       = 5'b11001;
localparam [7:3] ST0_SEEK_END        = 5'b00100;
localparam [7:3] ST0_SEEK_NOT_READY  = 5'b01101;
localparam [7:3] ST0_SEEK_NO_TRACK_0 = 5'b01110; // equipment check

localparam UPD765_SD_BUFF_TRACKINFO = 1'd0;
localparam UPD765_SD_BUFF_SECTOR = 1'd1;

`ifdef U765_DEBUG
localparam SECTOR_SYNC1 = 0;
localparam SECTOR_ID    = 1;
localparam SECTOR_SYNC2 = 2;
localparam SECTOR_DATA  = 3;
localparam SECTOR_END   = 4;

reg  [7:0] dbg_cmd /* synthesis noprune */;
reg [21:0] chksum;
reg [21:0] dbg_chksum /* synthesis noprune */;
reg [11:0] dbg_mainread /* synthesis noprune */;
reg  [7:0] dbg_mainstatus /* synthesis noprune */;
reg  [2:0] dbg_sector_state[2][2] /* synthesis noprune */;
`endif

typedef enum
{
 COMMAND_IDLE,

 COMMAND_READ_TRACK,

 COMMAND_WRITE_DELETED_DATA,
 COMMAND_WRITE_DATA,

 COMMAND_READ_DELETED_DATA,
 COMMAND_READ_DATA,

 COMMAND_RW_START,
 COMMAND_RW_SEARCH,
 COMMAND_RW_FOUND,
 COMMAND_HFE_MARK,
 COMMAND_HFE_DATA,
 COMMAND_HFE_GAP,
 COMMAND_RW_WEAK,
 COMMAND_RW_LOAD,
 COMMAND_RW_TRANSFER,
 COMMAND_RW_STORED,
 COMMAND_RW_MARK,
 COMMAND_RW_NEXT,

 COMMAND_FORMAT_START,
 COMMAND_FORMAT_END,
 COMMAND_READ_ID_SEARCH, // last state that needs the disk

 COMMAND_READ_ID,
 COMMAND_READ_ID1,

 COMMAND_FORMAT_TRACK,
 COMMAND_FORMAT_SETUP,

 COMMAND_RECALIBRATE,

 COMMAND_SENSE_INTERRUPT_STATUS,
 COMMAND_SENSE_INTERRUPT_STATUS1,
 COMMAND_SENSE_INTERRUPT_STATUS2,

 COMMAND_SPECIFY,
 COMMAND_SPECIFY_WR,

 COMMAND_SENSE_DRIVE_STATUS,
 COMMAND_SENSE_DRIVE_STATUS_RD,

 COMMAND_SEEK,
 COMMAND_SEEK_EXEC1,

 COMMAND_SETUP,

 COMMAND_READ_RESULTS,

 COMMAND_INVALID,
 COMMAND_INVALID1
} state_t;
state_t state;

// sector/trackinfo buffers
reg    [7:0] buff_data_in, buff_data_out, tinfo_data;
reg    [8:0] buff_addr, tinfo_addr;
reg          buff_wr, buff_wait;
reg          sd_buff_type;
reg          sd_cancel_active;
reg          sd_cancel_ack_seen;
reg          tinfo_hds, tinfo_ds0, tinfo_wait;
reg          hds, ds0;

// hps_io samples sd_rd/sd_wr as held requests and can acknowledge them after
// a CPC reset. Buffer data belongs to the cancelled command until that old
// request has completed its full ACK high/low handshake.
wire sd_accept_buff = ~reset & ~sd_cancel_active;

u765_dpram #(8, 11) tinfo_ram
(
	.clock(clk_sys),

	.address_a({tinfo_ds0,tinfo_hds,sd_buff_addr}),
	.data_a(sd_buff_dout),
	.wren_a(sd_buff_wr & sd_ack & sd_accept_buff &
			sd_buff_type == UPD765_SD_BUFF_TRACKINFO),
	.q_a(),

	.address_b({tinfo_ds0,tinfo_hds,tinfo_addr}),
	.data_b(),
	.wren_b(1'b0),
	.q_b(tinfo_data)
);

u765_dpram #(8, 9) sector_ram
(
	.clock(clk_sys),

	.address_a(sd_buff_addr),
	.data_a(sd_buff_dout),
	.wren_a(sd_buff_wr & sd_ack & sd_accept_buff &
			sd_buff_type == UPD765_SD_BUFF_SECTOR),
	.q_a(sd_buff_din),

	.address_b(buff_addr),
	.data_b(buff_data_out),
	.wren_b(buff_wr),
	.q_b(buff_data_in)
);

// Where each track's block is in the image and how long it is, both in units of 256
// bytes for DSK. HFE uses the head 0 slot for both heads, with its native
// 16-bit cylinder byte count and 16-bit starting LBA.
// single port buffer in RAM
logic [31:0] image_track_blocks[1024]; // {length, place} by drive, cylinder, side
reg    [9:0] image_track_blocks_addr = 0;
reg          image_track_blocks_wr;
reg   [31:0] image_track_blocks_out, image_track_blocks_in;
wire   [7:0] table_pages = image_track_blocks_in[23:16];
wire  [15:0] table_offset = image_track_blocks_in[15:0];

always @(posedge clk_sys) begin
	if (image_track_blocks_wr) begin
		image_track_blocks[image_track_blocks_addr] <= image_track_blocks_out;
		image_track_blocks_in <= image_track_blocks_out;
	end else begin
		image_track_blocks_in <= image_track_blocks[image_track_blocks_addr];
	end
end

//// SD Card control

// A mount, a replacement and an eject (size 0) all arrive as this edge.
reg  [1:0] old_mounted;
wire [1:0] media_change = img_mounted & ~old_mounted;

reg [15:0] mount_lba;
reg [5:0] hfe_block;
reg [1:0] image_hfe, image_v3;
reg [15:0] hfe_length[2];
reg image_ready[2], image_sides[2], image_trackinfo_dirty[2];

reg  [5:0] ack;
reg  [1:0] sd_rd_mount;
reg        sd_busy_mount;
reg  [1:0] sd_rd_tinfo;
reg        sd_busy_tinfo;
reg  [1:0] sd_rd_sector;
reg  [1:0] sd_wr_sector;
reg        sd_busy_sector;
reg [31:0] i_seek_pos;
reg        i_write_prev;
wire       sd_arbiter_idle = !sd_cancel_active & !sd_busy_mount &
							 !sd_busy_tinfo & !sd_busy_sector;

always @(posedge clk_sys) begin : sdcontrol
	if (|(media_change & (sd_rd | sd_wr))) begin
		// Main samples and serves a request in one step, and sends the mount from
		// the same loop. A request still raised here has therefore not been
		// sampled, and would now read or write the new image. Withdraw it.
		ack <= 0;
		sd_rd <= 0;
		sd_wr <= 0;
		sd_busy_mount <= 0;
		sd_busy_tinfo <= 0;
		sd_busy_sector <= 0;
		sd_cancel_active <= 0;
		sd_cancel_ack_seen <= 0;
	end else if (reset && !sd_cancel_active) begin
		ack <= 0;
		if (sd_busy_mount | sd_busy_tinfo | sd_busy_sector) begin
			// Do not withdraw a request which hps_io may already have sampled.
			// Without a transaction tag, retaining ownership until ACK falls is
			// the only way to keep its late response from acknowledging a fresh
			// mount, track-info, or sector request after reset.
			sd_cancel_active <= 1;
			sd_cancel_ack_seen <= sd_ack | (|ack);
			if (sd_ack | (|ack)) begin
				sd_rd <= 0;
				sd_wr <= 0;
			end
		end else begin
			sd_lba <= 0;
			sd_rd <= 0;
			sd_wr <= 0;
			sd_busy_mount <= 0;
			sd_busy_tinfo <= 0;
			sd_busy_sector <= 0;
			sd_buff_type <= UPD765_SD_BUFF_SECTOR;
			sd_cancel_active <= 0;
			sd_cancel_ack_seen <= 0;
		end
	end else if (sd_cancel_active) begin
		ack <= 0;
		if (sd_ack) begin
			sd_cancel_ack_seen <= 1;
			sd_rd <= 0;
			sd_wr <= 0;
		end
		if (sd_cancel_ack_seen && !sd_ack) begin
			sd_busy_mount <= 0;
			sd_busy_tinfo <= 0;
			sd_busy_sector <= 0;
			sd_cancel_active <= 0;
			sd_cancel_ack_seen <= 0;
			sd_lba <= 0;
			sd_buff_type <= UPD765_SD_BUFF_SECTOR;
		end
	end else begin
		ack <= {ack[4:0], sd_ack};
		if(ack[5:4] == 'b01)	begin
			sd_rd <= 0;
			sd_wr <= 0;
		end
		if(ack[5:4] == 'b10) begin
			sd_busy_mount <= 0;
			sd_busy_tinfo <= 0;
			sd_busy_sector <= 0;
		end

		// On a media change the FDC drops the drive's pending request this clock.
		if (sd_arbiter_idle && !media_change) begin
			if (sd_rd_mount != 2'b00) begin
				sd_lba <= mount_lba;
				sd_rd  <= sd_rd_mount;
				sd_buff_type <= UPD765_SD_BUFF_SECTOR;
				sd_busy_mount <= 1;
			end else if (sd_rd_tinfo != 2'b00) begin
				sd_lba <= image_hfe[tinfo_ds0] ? table_offset + hfe_block : table_offset[15:1];
				sd_rd  <= sd_rd_tinfo;
				sd_buff_type <= UPD765_SD_BUFF_TRACKINFO;
				sd_busy_tinfo <= 1;
			end else if (sd_rd_sector != 2'b00) begin
				sd_lba <= i_seek_pos[31:9];
				sd_rd  <= sd_rd_sector;
				sd_buff_type <= UPD765_SD_BUFF_SECTOR;
				sd_busy_sector <= 1;
			end else if (sd_wr_sector != 2'b00) begin
				sd_lba <= i_seek_pos[31:9] - i_write_prev;
				sd_wr  <= sd_wr_sector;
				sd_buff_type <= UPD765_SD_BUFF_SECTOR;
				sd_busy_sector <= 1;
			end
		end
	end
end

////

wire       rd = nWR & ~nRD;
wire       wr = ~nWR & nRD;

reg  [7:0] m_status;  //main status register
reg  [7:0] m_data;    //data register

assign dout = a0 ? m_data : m_status;

// B18 SNA save: observation copy of the present cylinder numbers. pcn is
// local to the fdc block, so it is copied one clock late instead of being
// read through a hierarchical name that Quartus synthesis does not accept.
reg  [7:0] snap_pcn_r[2];
assign snap_pcn_a = snap_pcn_r[0];
assign snap_pcn_b = snap_pcn_r[1];

// Bytes in a data field formatted with size code N.
function [15:0] FIELD_SIZE;
	input [7:0] n;
	begin
		FIELD_SIZE = |n[7:3] ? 16'h8000 : 16'h80 << n[2:0];
	end
endfunction

// Bytes that a command with size code N moves.
// MODEL LIMIT [FDC-SECTORS]: N=0 moves 80 bytes, whatever DTL says.
function [15:0] TRANSFER_SIZE;
	input [7:0] n;
	begin
		TRANSFER_SIZE = n ? FIELD_SIZE(n) : 16'd80;
	end
endfunction

// READ TRACK takes the field length from the command, even across an
// on-disk CRC, the following gap or another ID.
reg [7:0] i_n;
wire [1:0] hfe_loaded = image_hfe & {image_ready[1],image_ready[0]} &
                        ~{image_trackinfo_dirty[1],image_trackinfo_dirty[0]};

wire hfe_index, cell_valid, cell_bit, restart;
wire hfe_id, hfe_id_bad, hfe_dam, hfe_deleted, hfe_byte, hfe_end, hfe_data_bad;
wire [7:0] hfe_c, hfe_h, hfe_r, hfe_n, hfe_data;

u765_hfe track (
	.clk_sys, .reset, .ce, .loaded(hfe_loaded), .motor, .v3(image_v3),
	.drive(ds0), .side(hds & image_sides[ds0]),
	.length_a(hfe_length[0]), .length_b(hfe_length[1]),
	.wr(sd_busy_tinfo && image_hfe[tinfo_ds0] && sd_buff_wr && sd_ack && sd_accept_buff),
	.wr_addr({tinfo_ds0,hfe_block,sd_buff_addr}), .wr_data(sd_buff_dout),
	.index_passed(hfe_index), .cell_valid, .cell_bit, .restart
);

u765_mfm fields (
	.clk_sys, .reset(restart || state == COMMAND_HFE_GAP), .ce, .cell_valid, .cell_bit,
	.payload_size(FIELD_SIZE(i_n)), .take_data(state == COMMAND_HFE_MARK || state == COMMAND_HFE_DATA),
	.id_valid(hfe_id), .id_c(hfe_c), .id_h(hfe_h), .id_r(hfe_r), .id_n(hfe_n),
	.id_crc_bad(hfe_id_bad), .dam_valid(hfe_dam), .deleted(hfe_deleted),
	.data_valid(hfe_byte), .data_byte(hfe_data), .data_end(hfe_end), .data_crc_bad(hfe_data_bad)
);

always @(posedge clk_sys) begin : fdc

   //prefix internal CE protected registers with i_, so it's easier to write constraints

	//per-drive data
	reg[31:0] image_size[2];
	reg [23:0] lut_entry; // low three bytes of the HFE entry being assembled
	reg [7:0] image_tracks[2];
	reg [7:0] header_byte;
	reg [1:0] image_wp;
	reg       image_edsk[2]; //DSK - 0, EDSK - 1
	reg [2:0] image_scan_state[2];
	reg[19:0] i_steptimer[2], i_rpm_timer[2][2];
	reg [3:0] i_step_state[2]; //counting cycles for steptimer
	reg [7:0] i_byte_clk_cnt;
	reg       i_byte_clk_en;

	reg [7:0] i_current_track_sectors[2][2]; // sectors/track
	// Rotation selects a sector. Its ID and offset are usable once i_secinfo_valid is set.
	reg [7:0] i_current_sector_pos[2][2];
	reg       i_secinfo_valid[2][2];
	reg  [7:0] block_pages[2][2];   // the block of the current cylinder
	reg [15:0] block_offset[2][2];
	reg [7:0] ncn[2]; //new cylinder number
	reg [7:0] pcn[2]; //present cylinder number
	reg       disk_changed[2];
	reg [2:0] next_weak_sector[2];
	reg [2:0] seek_state[2];
	reg       i_seek_start[2];
	reg       int_state[2]; //an interrupt waits for SENSE INTERRUPT STATUS
	reg [7:3] int_st0[2];   //its ST0
	reg [1:0] ready_seen;   //READY of each drive when it was last polled
	reg [6:0] i_poll_cnt;   //bytes since the last poll, which is due at 64
	reg [1:0] i_seek_busy;  //counts down after a SEEK or RECALIBRATE command

	// sector search
	reg       sector_search_ds0;
	reg       sector_search_hds;
	reg [1:0] sector_search_state;
	reg[31:0] sector_offset[2][2]; // sector start offset in the image file
	reg [7:0] sector_c[2][2];      // C
	reg [7:0] sector_h[2][2];      // H
	reg [7:0] sector_r[2][2];      // R
	reg [7:0] sector_n[2][2];      // N
	reg [7:0] sector_st1[2][2];    // ST1
	reg [7:0] sector_st2[2][2];    // ST2
	reg [7:0] gap3[2][2];
	reg[15:0] sector_length[2][2]; // Actual data length
	reg[16:0] sector_byte_pos[2][2]; // Head position in the sector
	reg[16:0] sector_in_gap[2][2]; // Head position a quarter into the sector's GAP3
	reg[16:0] sector_gap_end[2][2]; // Head position of the end of its GAP3

	reg old_wr, old_rd;
	reg [7:0] i_track_size;
	reg [15:0] i_sector_size;
	reg [7:0] i_current_sector;
	reg [7:0] i_sector;
	reg [7:0] i_track_pos; //READ TRACK: position of the next sector to take
	reg i_index_seen, i_id_seen; //since the current sector search began
	reg [2:0] i_weak_sector;
	reg [15:0] i_bytes_to_read;
	reg [2:0] i_substate;
	reg [15:0] i_track_offset;
	reg [19:0] i_timeout;
	reg i_format, i_rtrack, i_write, i_rw_deleted;
	// Opcode bits 4-2. SCAN has 100 for equal, 110 for low or equal and 111 for high
	// or equal. Bit 2 is clear in every other sector command.
	reg [2:0] i_scan;
	reg i_alternate; // SCAN with STP = 2 takes every other sector
	reg i_new_mark; //WRITE: the sector list has another address mark or a bad CRC
	reg i_mark; //WRITE: storing the address mark and not the data
	reg i_data_bad; //the data CRC of the current sector
	reg [7:0] status[4]; //st0-3
	reg i_current_drive;
	reg [3:0] i_srt; //stepping rate
//	reg [3:0] i_hut; //head unload time
//	reg [6:0] i_hlt; //head load time
	// The ID that a command looks for. It advances with the sectors, and the
	// result phase returns it.
	reg [7:0] i_c;
	reg [7:0] i_h;
	reg [7:0] i_r;
	reg [7:0] i_eot;
	reg [7:0] i_gpl; //GAP3 length in bytes
	reg [7:0] i_sc;
	reg [7:0] i_d;

	reg i_mt;
	reg i_mfm;
	reg i_sk;

	// The track-block table and the Track-Info RAM serve three operations: the
	// header scan of a new image, the Track-Info reload of a drive and the lookup
	// of a sector ID. Each claims both as it leaves its idle or waiting state and
	// releases them as it returns, so these states are the only record of the
	// owner. At most one claim is granted per enable. The scan goes first because
	// it replaces what the others read, then the reload, which the lookup of the
	// same drive depends on.
	logic metadata_free, grant_scan, grant_reload, grant_lookup, tinfo_done;
	logic [1:0] track_ready;
	logic executing, side, head_moves, id_passed, index_passed;
	logic id_crc_bad, id_match, no_data_field, wrong_mark, data_bad;
	logic [1:0] drive_ready, seeking, sector_ends, track_ends;
	logic [15:0] field_size, lookup_size;
	logic [7:0] track_pages, id_c, id_h, id_r, id_n;
	logic [15:0] lut_length;
	logic [16:0] lut_end;
	logic invalid_header;

	logic [15:0] lookup_offset, format_offset;
	logic [11:0] format_halves;
	logic [4:0] format_entry;
	logic format_fits, format_in_list, format_id;
	logic own_byte; //the controller supplies the next byte to store, not the CPU
	logic [7:0] format_byte;

	lut_length = {buff_data_in,lut_entry[23:16]};
	lut_end = {1'b0,lut_entry[15:0]} + lut_length[15:9] + (|lut_length[8:0]);

	// An extended image lists the length of each track, a standard one has one for all.
	track_pages = image_edsk[i_current_drive] ? buff_data_in : i_track_size;

	metadata_free = image_scan_state[0] < 2 && image_scan_state[1] < 2 &&
	                seek_state[0] < 3 && seek_state[1] < 3 &&
	                sector_search_state == 0;
	track_ready[0] = !image_hfe[0] && image_ready[0] && !image_trackinfo_dirty[0];
	track_ready[1] = !image_hfe[1] && image_ready[1] && !image_trackinfo_dirty[1];
	grant_scan = metadata_free && image_scan_state[i_current_drive] == 1 &&
	             sd_arbiter_idle && state == COMMAND_IDLE;
	grant_reload = metadata_free && !grant_scan && seek_state[i_current_drive] == 0 &&
	               !i_seek_start[i_current_drive] &&
	               image_ready[i_current_drive] && image_trackinfo_dirty[i_current_drive];
	grant_lookup = metadata_free && !grant_scan && !grant_reload;

	lookup_offset = block_offset[sector_search_ds0][sector_search_hds];
	// The data bytes of the looked-up sector that the image stores in its field.
	lookup_size = FIELD_SIZE(sector_n[sector_search_ds0][sector_search_hds]);
	if (sector_length[sector_search_ds0][sector_search_hds] < lookup_size)
		lookup_size = sector_length[sector_search_ds0][sector_search_hds];

	// The end of a sector's GAP3, and of the track, on each side of the current
	// drive. The track is at least one turn long.
	for (int i=0; i<2; i++) begin
		sector_ends[i] = i_byte_clk_en && i_secinfo_valid[i_current_drive][i] &&
		                 sector_byte_pos[i_current_drive][i] >= sector_gap_end[i_current_drive][i];
		track_ends[i] = sector_ends[i] && i_rpm_timer[i_current_drive][i] == TRACK_TIME &&
		                i_current_sector_pos[i_current_drive][i] + 1 >= i_current_track_sectors[i_current_drive][i];
	end

	// What passes under the selected head on this enable.
	// MODEL LIMIT [FDC-ONE-HEAD]: a drive with a one-sided disk has one head and
	// ignores the side signal. No track has single-density (FM) marks [FDC-SECTORS].
	drive_ready = motor & ready & {image_ready[1], image_ready[0]};
	for (int i=0; i<2; i++)
		seeking[i] = i_seek_start[i] || seek_state[i] == 1 || seek_state[i] == 2;
	executing = state >= COMMAND_RW_START && state <= COMMAND_READ_ID_SEARCH;
	side = hds & image_sides[ds0];
	head_moves = i_byte_clk_en && i_current_drive == ds0 && i_secinfo_valid[ds0][side] &&
	             !image_trackinfo_dirty[ds0];
	id_passed = head_moves && i_mfm && i_current_track_sectors[ds0][side] != 0 &&
	            sector_byte_pos[ds0][side] == SECTOR_IDAM_POS + SECTOR_IDAM_LENGTH;
	index_passed = head_moves && track_ends[side];
	if (image_hfe[ds0]) begin
		id_passed = hfe_id && i_mfm;
		index_passed = hfe_index;
	end

	// An image marks a bad ID CRC with DE alone, a bad data CRC with DE and DD,
	// and an ID without a data field with MA and MD.
	id_c = image_hfe[ds0] ? hfe_c : sector_c[ds0][side];
	id_h = image_hfe[ds0] ? hfe_h : sector_h[ds0][side];
	id_r = image_hfe[ds0] ? hfe_r : sector_r[ds0][side];
	id_n = image_hfe[ds0] ? hfe_n : sector_n[ds0][side];
	id_crc_bad = image_hfe[ds0] ? hfe_id_bad : sector_st1[ds0][side][5] && !sector_st2[ds0][side][5];
	no_data_field = !image_hfe[ds0] && sector_st1[ds0][side][0] && sector_st2[ds0][side][0];
	id_match = id_c == i_c && id_h == i_h && id_r == i_r && id_n == i_n;
	wrong_mark = !i_write && (sector_st2[ds0][side][6] ^ i_rw_deleted);
	// The CRC is also wrong when the command reads another length than the field has.
	field_size = FIELD_SIZE(sector_n[ds0][side]);
	data_bad = !i_write && ((sector_st1[ds0][side][5] && sector_st2[ds0][side][5]) ||
	                        sector_n[ds0][side] != i_n ||
	                        sector_length[ds0][side] < TRANSFER_SIZE(sector_n[ds0][side]));

	// FORMAT writes a track's block from byte &14 of its Track-Info to the end of the
	// last sector: N, SC, GPL and D, the list of 29 sectors, then D in every field. The
	// CPU sends the C, H, R and N of each sector. i_seek_pos tells which byte is next.
	// The image cannot grow, so the block limits what a track can hold.
	format_offset = block_offset[ds0][side];
	format_halves = i_sc[4:0] << i_n[2:0]; //128 bytes each
	format_fits = i_sc <= 29 && !i_n[7:3] && format_halves[11:1] + format_halves[0] < block_pages[ds0][side];
	format_entry = i_seek_pos[7:3] - 5'd3;
	format_in_list = i_seek_pos[23:8] == format_offset && i_seek_pos[7:3] >= 3;
	format_id = format_in_list && format_entry < i_sc && !i_seek_pos[2];
	if (i_seek_pos[23:8] != format_offset) format_byte = i_d;
	else if (format_in_list)
		format_byte = format_entry >= i_sc ? 8'd0 :
		              !image_edsk[ds0] ? 8'd0 :
		              i_seek_pos[2:0] == 6 ? {i_n == 0, 7'd0} :
		              i_seek_pos[2:0] == 7 ? 8'd1 << i_n[2:0] >> 1 : 8'd0;
	else case (i_seek_pos[1:0])
		0: format_byte = i_n;
		1: format_byte = i_sc;
		2: format_byte = i_gpl;
		3: format_byte = i_d;
	endcase

	own_byte = i_mark || (i_format && !format_id);

	buff_wr <= 0;
	buff_wait <= 0;
	tinfo_wait <= 0;
	image_track_blocks_wr <= 0;
	snap_pcn_r <= pcn;

	old_mounted <= img_mounted;

	if (ce) begin
		i_current_drive <= ~i_current_drive;
		if (i_current_drive) begin
			i_byte_clk_cnt <= i_byte_clk_cnt + 1'd1;
			i_byte_clk_en <= 0;
			if (i_byte_clk_cnt == (CYCLES*32/1000-1)) begin// 32us/byte
				i_byte_clk_cnt <= 0;
				i_byte_clk_en <= 1;
			end
		end
	end

   //Process the image file
	if (ce) begin
		case (image_scan_state[i_current_drive])
			0: ;//no new image
			1: //read the first 512 byte
				if (grant_scan) begin
					mount_lba <= 0;
					image_hfe[i_current_drive] <= 0;
					sd_rd_mount[i_current_drive] <= 1;
					i_track_offset<= 16'h1; //offset 100h
					image_track_blocks_addr <= {i_current_drive, 9'd0};
					buff_addr <= 0;
					buff_wait <= 1;
					image_scan_state[i_current_drive] <= 2;
				end
			2: //process the header
			if (!sd_busy_mount & sd_rd_mount == 2'b00) begin
				if (!buff_wait) begin
					if (buff_addr == 0) begin
						if (buff_data_in == "H") begin
							image_hfe[i_current_drive] <= 1;
							image_wp[i_current_drive] <= 1;
							image_scan_state[i_current_drive] <= 4;
						end else if (buff_data_in == "E")
							image_edsk[i_current_drive] <= 1;
						else if (buff_data_in == "M")
							image_edsk[i_current_drive] <= 0;
						else begin
							image_ready[i_current_drive] <= 0;
							image_scan_state[i_current_drive] <= 0;
						end
					end else if (buff_addr == 9'h30) image_tracks[i_current_drive] <= buff_data_in;
					else if (buff_addr == 9'h31) image_sides[i_current_drive] <= buff_data_in[1];
					else if (buff_addr == 9'h33) i_track_size <= buff_data_in;
					else if (buff_addr >= 9'h34) begin
						if (image_track_blocks_addr[8:1] != image_tracks[i_current_drive]) begin
							image_track_blocks_wr <= 1;
							image_track_blocks_out <= {8'd0, track_pages, i_track_offset};
							i_track_offset <= i_track_offset + track_pages;
							image_scan_state[i_current_drive] <= 3;
						end else begin
							image_ready[i_current_drive] <= 1;
							image_scan_state[i_current_drive] <= 0;
							image_trackinfo_dirty[i_current_drive] <= 1;
						end
					end
					buff_addr <= buff_addr + 1'd1;
					buff_wait <= 1;
				end
			end else if (sd_busy_mount) begin
				sd_rd_mount <= 0;
			end
			3: begin
					image_track_blocks_addr <= image_track_blocks_addr + { ~image_sides[i_current_drive], image_sides[i_current_drive] };
					image_scan_state[i_current_drive] <= 2;
				end
			4: begin
				// HXCPICFE or HXCHFEV3, revision 0, IBM MFM at 250 kbit/s. Reject alternate
				// encodings on track zero. A single LUT block holds 128 cylinders.
				invalid_header = 0;
				case (buff_addr)
					1: invalid_header = buff_data_in != "X";
					2: invalid_header = buff_data_in != "C";
					3: begin
						image_v3[i_current_drive] <= buff_data_in == "H";
						invalid_header = buff_data_in != "H" && buff_data_in != "P";
					end
					4: invalid_header = buff_data_in != (image_v3[i_current_drive] ? "F" : "I");
					5: invalid_header = buff_data_in != (image_v3[i_current_drive] ? "E" : "C");
					6: invalid_header = buff_data_in != (image_v3[i_current_drive] ? "V" : "F");
					7: invalid_header = buff_data_in != (image_v3[i_current_drive] ? "3" : "E");
					8,11: invalid_header = buff_data_in != 0;
					9: begin
						image_tracks[i_current_drive] <= buff_data_in;
						invalid_header = !buff_data_in || buff_data_in > 128;
					end
					10: begin
						image_sides[i_current_drive] <= buff_data_in[1];
						invalid_header = buff_data_in != 1 && buff_data_in != 2;
					end
					// V3 writers estimate the header rate from the first
					// track length. Its RATE opcodes supply the actual timing.
					12,22,24: header_byte <= buff_data_in;
					13: invalid_header = image_v3[i_current_drive] ?
					    {buff_data_in,header_byte} < 200 || {buff_data_in,header_byte} > 300 :
					    {buff_data_in,header_byte} != 250;
					18: mount_lba[7:0] <= buff_data_in;
					19: mount_lba[15:8] <= buff_data_in;
					23,25: invalid_header = !header_byte && buff_data_in != 0 &&
					                         (buff_addr == 23 || image_sides[i_current_drive]);
					default: ;
				endcase
				buff_addr <= buff_addr + 1'd1;
				if (invalid_header) image_scan_state[i_current_drive] <= 0;
				else if (buff_addr == 25) begin
					if (!mount_lba || mount_lba >= image_size[i_current_drive][31:9])
						image_scan_state[i_current_drive] <= 0;
					else begin
						sd_rd_mount[i_current_drive] <= 1;
						buff_addr <= 0;
						image_scan_state[i_current_drive] <= 5;
					end
				end
			end
			5: // Validate all spans before exposing the disk to a command.
			if (sd_busy_mount) sd_rd_mount <= 0;
			else if (!sd_rd_mount) begin
				buff_addr <= buff_addr + 1'd1;
				case (buff_addr[1:0])
					0: begin
						image_track_blocks_addr <= {i_current_drive,1'b0,buff_addr[8:2],1'b0};
						lut_entry[7:0] <= buff_data_in;
					end
					1: lut_entry[15:8] <= buff_data_in;
					2: lut_entry[23:16] <= buff_data_in;
					3: if (!lut_length || lut_length[0] || lut_length > 32768 ||
					       lut_entry[15:0] <= mount_lba || lut_end > image_size[i_current_drive][31:9])
						image_scan_state[i_current_drive] <= 0;
					else begin
						image_track_blocks_out <= {buff_data_in,lut_entry};
						image_track_blocks_wr <= 1;
						if (image_track_blocks_addr[8:1] + 1 == image_tracks[i_current_drive]) begin
							image_ready[i_current_drive] <= 1;
							image_trackinfo_dirty[i_current_drive] <= 1;
							image_scan_state[i_current_drive] <= 0;
						end
					end
				endcase
			end
			default: image_scan_state[i_current_drive] <= 0;
		endcase
	end

	//the FDC
	if (reset) begin
		sd_rd_mount <= 0;
		sd_rd_tinfo <= 0;
		sd_rd_sector <= 0;
		sd_wr_sector <= 0;
		m_status <= 8'h80;
		state <= COMMAND_IDLE;
		status[0] <= 0;
		status[1] <= 0;
		status[2] <= 0;
		ncn <= '{ 0, 0 };
		pcn <= '{ 0, 0 };
		int_state <= '{ 0, 0 };
		int_st0 <= '{ 0, 0 };
		ready_seen <= 0;
		i_seek_busy <= 0;
		i_poll_cnt <= 0;
		seek_state <= '{ 0, 0 };
		i_seek_start <= '{ 0, 0 };
		disk_changed <= '{ 0, 0 };
		image_trackinfo_dirty <= '{ 1, 1 };
		i_secinfo_valid <= '{ '{ 0, 0}, '{ 0, 0} };
		//restart "mounting" of image(s)
		if (image_scan_state[0]) image_scan_state[0] <= 1;
		if (image_scan_state[1]) image_scan_state[1] <= 1;
		sector_search_state <= 0;
		i_srt <= 4;
	end else if (ce) begin

		old_wr <= wr;
		old_rd <= rd;

		//seek
		tinfo_done = 0; //the Track-Info of one side is loaded, or it has none
		case(seek_state[i_current_drive])
			0: // idle state
			if (i_seek_start[i_current_drive]) begin
				seek_state[i_current_drive] <= 1;
				i_seek_start[i_current_drive] <= 0;
			end else if (grant_reload)
				seek_state[i_current_drive] <= 3; // reload trackinfo if the track changed

			1: if (pcn[i_current_drive] == ncn[i_current_drive]) begin
					if (!int_st0[i_current_drive][3]) begin //else already reported as not ready
						int_state[i_current_drive] <= 1;
						if (!drive_ready[i_current_drive]) int_st0[i_current_drive] <= ST0_SEEK_NOT_READY;
					end
					seek_state[i_current_drive] <= 0; 
				end else begin
					image_trackinfo_dirty[i_current_drive] <= 1;  // re-read trackinfo for the new track
					if (fast || !drive_ready[i_current_drive]) begin
						pcn[i_current_drive] <= ncn[i_current_drive];
					end else begin
						if (pcn[i_current_drive] > ncn[i_current_drive]) pcn[i_current_drive] <= pcn[i_current_drive] - 1'd1;
						if (pcn[i_current_drive] < ncn[i_current_drive]) pcn[i_current_drive] <= pcn[i_current_drive] + 1'd1;
						i_step_state[i_current_drive] <= i_srt;
						i_steptimer[i_current_drive] <= CYCLES;
						seek_state[i_current_drive] <= 2;
					end
				end

			2: if(i_steptimer[i_current_drive]) begin
					i_steptimer[i_current_drive] <= i_steptimer[i_current_drive] - 1'd1;
				end else if (~&i_step_state[i_current_drive]) begin
					i_step_state[i_current_drive] <= i_step_state[i_current_drive] + 1'd1;
					i_steptimer[i_current_drive] <= CYCLES;
				end else begin
					seek_state[i_current_drive] <= 1;
				end

			3: // reload trackinfo for the new track
			begin
				$display("reload trackinfo: drive %d track %d", i_current_drive, pcn[i_current_drive]);
				sector_byte_pos[i_current_drive] <= '{ 0, 0 };
				i_current_track_sectors[i_current_drive] <= '{ 0, 0 };
				i_secinfo_valid[i_current_drive] <= '{ 0, 0 };
				next_weak_sector[i_current_drive] <= 0;
				image_track_blocks_addr <= { i_current_drive, pcn[i_current_drive], 1'b0 };
				tinfo_ds0 <= i_current_drive;
				tinfo_hds <= 0;
				tinfo_wait <= 1;
				seek_state[i_current_drive] <= 4;
			end

			4: // past this image's last track, the table still holds an earlier image's blocks
			if (sd_arbiter_idle & !tinfo_wait) begin
				block_pages[i_current_drive][tinfo_hds] <= table_pages;
				block_offset[i_current_drive][tinfo_hds] <= table_offset;
				if (image_hfe[i_current_drive]) begin
					hfe_block <= 0;
					if (pcn[i_current_drive] < image_tracks[i_current_drive]) begin
						hfe_length[i_current_drive] <= image_track_blocks_in[31:16];
						sd_rd_tinfo[i_current_drive] <= 1;
						seek_state[i_current_drive] <= 5;
					end else begin
						hfe_length[i_current_drive] <= 0;
						tinfo_done = 1;
					end
				end else if (image_ready[i_current_drive] && pcn[i_current_drive] < image_tracks[i_current_drive] &&
				    table_pages != 0) begin
					sd_rd_tinfo[i_current_drive] <= 1;
					seek_state[i_current_drive] <= 5;
				end else begin
					$display("reload trackinfo: empty track");
					block_pages[i_current_drive][tinfo_hds] <= 0;
					tinfo_done = 1;
				end
			end

			5:
			if (sd_arbiter_idle & sd_rd_tinfo == 2'b00) begin
				if (image_hfe[i_current_drive]) begin
					if ({1'b0,hfe_block,9'd0} + 512 >= hfe_length[i_current_drive])
						tinfo_done = 1;
					else begin
						hfe_block <= hfe_block + 1'b1;
						sd_rd_tinfo[i_current_drive] <= 1;
					end
				end else begin
					tinfo_addr <= {table_offset[0], 8'h16}; //gap3 length
					tinfo_wait <= 1;
					seek_state[i_current_drive] <= 6;
				end
			end else if (sd_busy_tinfo) begin
				// A sector request on the other drive may win the bus on the
				// clock that raises this request. Wait for our own grant.
				sd_rd_tinfo <= 0;
			end

			6:
			if (!tinfo_wait) begin
				gap3[i_current_drive][tinfo_hds] <= tinfo_data;
				tinfo_addr <= {table_offset[0], 8'h15}; //number of sectors
				tinfo_wait <= 1;
				seek_state[i_current_drive] <= 7;
			end

			7:
			if (!tinfo_wait) begin
				i_current_track_sectors[i_current_drive][tinfo_hds] <= tinfo_data;

				// Keep the rotational position if the new layout has that sector.
				if (i_current_sector_pos[i_current_drive][tinfo_hds] >= tinfo_data) begin
					i_current_sector_pos[i_current_drive][tinfo_hds] <= 0;
					i_rpm_timer[i_current_drive][tinfo_hds] <= 0;
				end

				tinfo_done = 1;
			end

		endcase

		if (tinfo_done) begin
			if (image_hfe[i_current_drive] || tinfo_hds == image_sides[i_current_drive]) begin
				image_trackinfo_dirty[i_current_drive] <= 0;
				seek_state[i_current_drive] <= 0;
			end else begin //read TrackInfo from the other head if 2 sided
				image_track_blocks_addr <= { i_current_drive, pcn[i_current_drive], 1'b1 };
				tinfo_hds <= 1;
				tinfo_wait <= 1;
				seek_state[i_current_drive] <= 4;
			end
		end

		//sector search
		case(sector_search_state)
			0: // check for new sector data requests
			if (!grant_lookup) begin
				// another operation owns the track metadata
			end else if (!i_secinfo_valid[0][0] && track_ready[0]) begin
				{sector_search_ds0, sector_search_hds} <= 2'b00;
				sector_search_state <= 1;
			end else if (!i_secinfo_valid[0][1] && track_ready[0]) begin
				{sector_search_ds0, sector_search_hds} <= 2'b01;
				sector_search_state <= 1;
			end else if (!i_secinfo_valid[1][0] && track_ready[1]) begin
				{sector_search_ds0, sector_search_hds} <= 2'b10;
				sector_search_state <= 1;
			end else if (!i_secinfo_valid[1][1] && track_ready[1]) begin
				{sector_search_ds0, sector_search_hds} <= 2'b11;
				sector_search_state <= 1;
			end

			1:
			begin
				i_current_sector <= 0;
				// TrackInfo+256bytes, and another +256 bytes if sectors/track > 29 -
				// Simon Owen's extension for Puffy's Saga and other Rubi's protected EDSK files
				sector_offset[sector_search_ds0][sector_search_hds] <=
					{lookup_offset + ((i_current_track_sectors[sector_search_ds0][sector_search_hds] > 29) ? 2'd2 : 2'd1), 8'd0};
				tinfo_addr <= {lookup_offset[0], 8'h14}; //sector size
				tinfo_hds <= sector_search_hds;
				tinfo_ds0 <= sector_search_ds0;
				tinfo_wait <= 1;
				sector_search_state <= 2;
			end

			//process trackInfo + sectorInfo
			2:
			if (~tinfo_wait) begin
				if (tinfo_addr[7:0] == 8'h14) begin
					if (!image_edsk[sector_search_ds0]) sector_length[sector_search_ds0][sector_search_hds] <= 16'h80 << tinfo_data[2:0];
					tinfo_addr[7:0] <= 8'h18; //sector info list
					tinfo_wait <= 1;
				end else if (i_current_sector == 8'h1D && ~tinfo_addr[0]) begin
					// hack: synthesize an entry for the 30th sector, since EDSK format doesn't have place for it,
					// and its sectorinfo slips into the next data block.
					sector_r[sector_search_ds0][sector_search_hds] <= sector_r[sector_search_ds0][sector_search_hds] + 1'd1;
					sector_n[sector_search_ds0][sector_search_hds] <= 8'h02; // Le Maraudeur
					sector_length[sector_search_ds0][sector_search_hds] <= 16'h200;
					sector_st1[sector_search_ds0][sector_search_hds] <= 0;
					sector_st2[sector_search_ds0][sector_search_hds] <= 0;
					sector_search_state <= 3;
				end else begin
					//process sector info list
					case (tinfo_addr[2:0])
						0: sector_c[sector_search_ds0][sector_search_hds] <= tinfo_data;
						1: sector_h[sector_search_ds0][sector_search_hds] <= tinfo_data;
						2: sector_r[sector_search_ds0][sector_search_hds] <= tinfo_data;
						3: sector_n[sector_search_ds0][sector_search_hds] <= tinfo_data;
						4: sector_st1[sector_search_ds0][sector_search_hds] <= tinfo_data;
						5: sector_st2[sector_search_ds0][sector_search_hds] <= tinfo_data;
						6: if (image_edsk[sector_search_ds0]) sector_length[sector_search_ds0][sector_search_hds][7:0] <= tinfo_data;
						7: begin
								if (image_edsk[sector_search_ds0]) sector_length[sector_search_ds0][sector_search_hds][15:8] <= tinfo_data;
								sector_search_state <= 3;
							end
					endcase
					tinfo_addr <= tinfo_addr + 1'd1;
					tinfo_wait <= 1;
				end
			end

			//found the sector?
			3:
			if (i_current_sector == i_current_sector_pos[sector_search_ds0][sector_search_hds] &&
			    i_current_track_sectors[sector_search_ds0][sector_search_hds] != 0) begin
			/*
				$display("found sector no. %d (C=%d H=%d R=%d N=%d ST1=%d ST2=%d length=%d)", 
					i_current_sector, 
					sector_c[sector_search_ds0][sector_search_hds],
					sector_h[sector_search_ds0][sector_search_hds],
					sector_r[sector_search_ds0][sector_search_hds],
					sector_n[sector_search_ds0][sector_search_hds],
					sector_st1[sector_search_ds0][sector_search_hds],
					sector_st2[sector_search_ds0][sector_search_hds],
					sector_length[sector_search_ds0][sector_search_hds]);
			*/
				i_secinfo_valid[sector_search_ds0][sector_search_hds] <= 1;
				sector_in_gap[sector_search_ds0][sector_search_hds] <= lookup_size +
					(SECTOR_EXTRA_DATA_LEN - 1 + (gap3[sector_search_ds0][sector_search_hds]>>2));
				sector_gap_end[sector_search_ds0][sector_search_hds] <= lookup_size +
					(SECTOR_EXTRA_DATA_LEN - 1 + gap3[sector_search_ds0][sector_search_hds]);
				sector_search_state <= 0;
			end else if (i_current_sector + 1 >= i_current_track_sectors[sector_search_ds0][sector_search_hds]) begin
				//an unformatted track turns without IDs
				i_secinfo_valid[sector_search_ds0][sector_search_hds] <= 1;
				sector_gap_end[sector_search_ds0][sector_search_hds] <= 0;
				sector_search_state <= 0;
			end else begin
				sector_offset[sector_search_ds0][sector_search_hds] <= sector_offset[sector_search_ds0][sector_search_hds] + sector_length[sector_search_ds0][sector_search_hds];
				i_current_sector <= i_current_sector + 1'd1;
				sector_search_state <= 2;
			end

		endcase

		//disk rotation
		if (motor[i_current_drive]) begin
			for (int i=0; i<2 ;i++) begin
				if (i_secinfo_valid[i_current_drive][i] && i_rpm_timer[i_current_drive][i] != TRACK_TIME)
					i_rpm_timer[i_current_drive][i] <= i_rpm_timer[i_current_drive][i] + 1'd1;

`ifdef U765_DEBUG
				if (sector_byte_pos[i_current_drive][i] == SECTOR_SYNC1_START) dbg_sector_state[i_current_drive][i] <= SECTOR_SYNC1;
				if (sector_byte_pos[i_current_drive][i] == SECTOR_IDAM_POS)    dbg_sector_state[i_current_drive][i] <= SECTOR_ID;
				if (sector_byte_pos[i_current_drive][i] == SECTOR_SYNC2_START) dbg_sector_state[i_current_drive][i] <= SECTOR_SYNC2;
				if (sector_byte_pos[i_current_drive][i] == SECTOR_DATA_START)  dbg_sector_state[i_current_drive][i] <= SECTOR_DATA;
`endif

				if (i_secinfo_valid[i_current_drive][i] & i_byte_clk_en)
					sector_byte_pos[i_current_drive][i] <= sector_byte_pos[i_current_drive][i] + 1'd1;

				// HARDWARE VERIFIED [FDC-FORMAT-ID]: READ ID immediately after FORMAT sees the first ID.
				if (track_ends[i]) begin
					i_current_sector_pos[i_current_drive][i] <= 0;
					sector_byte_pos[i_current_drive][i] <= 0;
					i_secinfo_valid[i_current_drive][i] <= 0;
					i_rpm_timer[i_current_drive][i] <= 0;
				end else if (sector_ends[i] &&
				             i_current_sector_pos[i_current_drive][i] + 1 < i_current_track_sectors[i_current_drive][i]) begin
					i_current_sector_pos[i_current_drive][i] <= i_current_sector_pos[i_current_drive][i] + 1'd1;
					sector_byte_pos[i_current_drive][i] <= 0;
					i_secinfo_valid[i_current_drive][i] <= 0;
				end
			end
		end

		// A drive shows busy until SENSE INTERRUPT STATUS takes the end of its seek.
		m_status[UPD765_MAIN_D0B] <= seeking[0] | (int_state[0] & int_st0[0][5]);
		m_status[UPD765_MAIN_D1B] <= seeking[1] | (int_state[1] & int_st0[1][5]);
		// The controller still shows busy 37 us after these two commands (exerciser
		// recal_nr), here for 64 to 96 us. It takes the next command all the same.
		if (i_byte_clk_en && i_current_drive && i_seek_busy) i_seek_busy <= i_seek_busy - 1'd1;
		if (i_byte_clk_en && i_current_drive && !i_poll_cnt[6]) i_poll_cnt <= i_poll_cnt + 1'd1;
		m_status[UPD765_MAIN_CB] <= state != COMMAND_IDLE || i_seek_busy;

`ifdef U765_DEBUG
		if (~old_rd & rd & ~a0) begin
			dbg_mainread <= dbg_mainread + 1'd1;
			dbg_mainstatus <= m_status;
		end
`endif

		// A command ends as not ready when its disk goes, because the new header is
		// only scanned once this state machine is idle. A byte already offered is
		// transferred first, or the CPU would take ST0 for data. The arbiter takes a
		// pending request first, because only a sector command withdraws it.
		// MODEL LIMIT [FDC-SECTORS]: a motor that stops has the same effect at once.
		if (!drive_ready[ds0] && !m_status[UPD765_MAIN_RQM] && executing &&
		    sd_rd_sector == 2'b00 && sd_wr_sector == 2'b00) begin
			status[0] <= 8'h48;
			status[1] <= 0;
			status[2] <= 0;
			if (i_format | i_mark) image_trackinfo_dirty[ds0] <= 1; //the new header may be stored
			state <= COMMAND_READ_RESULTS;
		end else
		case(state)
			COMMAND_IDLE:
			begin
				m_status[UPD765_MAIN_DIO] <= 0;
				m_status[UPD765_MAIN_RQM] <= !image_scan_state[0] & !image_scan_state[1];

				if (~old_wr & wr & a0 & !image_scan_state[0] & !image_scan_state[1]) begin
					i_mt <= din[7];
					i_mfm <= din[6];
					i_sk <= din[5];
					i_scan <= din[4:2];
					i_format <= 0;
					i_mark <= 0;
					i_seek_busy <= 0;
					// MODEL LIMIT [FDC-READY]: any other command drops the interrupts
					// that wait. SEEK and RECALIBRATE keep the end of the other seek.
					if (din != 8'h08) begin
						ready_seen <= drive_ready;
						for (int i=0; i<2; i++)
							if (!int_st0[i][5] || (din != 8'h07 && din != 8'h0F)) int_state[i] <= 0;
					end

`ifdef U765_DEBUG
					dbg_cmd <= din;
					dbg_mainread <= 0;
`endif

					i_substate <= 0;
					casez (din[7:0])
						8'b???_00110: state <= COMMAND_READ_DATA;
						8'b???_01100: state <= COMMAND_READ_DELETED_DATA;
						8'b???_00101: state <= COMMAND_WRITE_DATA;
						8'b???_01001: state <= COMMAND_WRITE_DELETED_DATA;
						8'b???_00010: state <= COMMAND_READ_TRACK;
						8'b0?0_01010: state <= COMMAND_READ_ID;
						8'b0?0_01101: state <= COMMAND_FORMAT_TRACK;
						8'b???_10001,          // SCAN EQUAL
						8'b???_11001,          // SCAN LOW OR EQUAL
						8'b???_11101: state <= COMMAND_READ_DATA; // SCAN HIGH OR EQUAL
						8'b000_00111: state <= COMMAND_RECALIBRATE;
						8'b000_01000: state <= COMMAND_SENSE_INTERRUPT_STATUS;
						8'b000_00011: state <= COMMAND_SPECIFY;
						8'b000_00100: state <= COMMAND_SENSE_DRIVE_STATUS;
						8'b000_01111: state <= COMMAND_SEEK;
						default: state <= COMMAND_INVALID;
					endcase
				end else begin
					if (~old_rd & rd & a0) m_data <= 8'hff;
					// Between commands the controller polls the drives every 2.048 ms, or as
					// soon as a command ends. A change of READY interrupts, and replaces an
					// older one. The end of a seek goes first.
					if (i_poll_cnt[6]) begin
						i_poll_cnt <= 0;
						for (int i=0; i<2; i++)
							if (!seeking[i] && !(int_state[i] && int_st0[i][5]) && drive_ready[i] != ready_seen[i]) begin
								ready_seen[i] <= drive_ready[i];
								int_state[i] <= 1;
								int_st0[i] <= drive_ready[i] ? ST0_READY : ST0_NOT_READY;
							end
					end
				end
			end

			COMMAND_SENSE_INTERRUPT_STATUS:
			begin
				m_status[UPD765_MAIN_DIO] <= 1;
				state <= COMMAND_SENSE_INTERRUPT_STATUS1;
			end

			COMMAND_SENSE_INTERRUPT_STATUS1:
			if (~old_rd & rd & a0) begin
				ds0 <= !int_state[0]; //the other drive can finish before the next read
				if (int_state[0] | int_state[1]) begin
					m_data <= int_state[0] ? {int_st0[0], 3'd0} : {int_st0[1], 3'd1};
					state <= COMMAND_SENSE_INTERRUPT_STATUS2;
				end else begin
					m_data <= 8'h80;
					state <= COMMAND_IDLE;
				end;
			end

			COMMAND_SENSE_INTERRUPT_STATUS2:
			if (~old_rd & rd & a0) begin
				m_data <= ncn[ds0]; //the head has arrived there, or is not ready
				int_state[ds0] <= 0;
				state <= COMMAND_IDLE;
			end

			COMMAND_SENSE_DRIVE_STATUS:
			begin
				if (~old_wr & wr & a0) begin
					state <= COMMAND_SENSE_DRIVE_STATUS_RD;
					m_status[UPD765_MAIN_DIO] <= 1;
					ds0 <= din[0];
				end
			end

			COMMAND_SENSE_DRIVE_STATUS_RD:
			if (~old_rd & rd & a0) begin
				m_data <= { 1'b0,
							(ready[ds0] & image_wp[ds0]) | disk_changed[ds0], //bit6:WP (also "disc changed" latch)
							drive_ready[ds0],                   //ready
							image_ready[ds0] & !pcn[ds0],       //track 0
							image_ready[ds0] & image_sides[ds0],//two sides
							image_ready[ds0] & hds,             //head address
							1'b0,                               //us1
							ds0 };                              //us0
				disk_changed[ds0] <= 0;
				state <= COMMAND_IDLE;
			end

			COMMAND_SPECIFY:
			begin
				if (~old_wr & wr & a0) begin
//					i_hut <= din[3:0];
					i_srt <= din[7:4];
					state <= COMMAND_SPECIFY_WR;
				end
			end

			COMMAND_SPECIFY_WR:
			if (~old_wr & wr & a0) begin
//				i_hlt <= din[7:1];
				state <= COMMAND_IDLE;
			end

			// Without a turning disk RECALIBRATE and SEEK end at once. RECALIBRATE still
			// sets PCN to 0, and gives up after 77 steps.
			// MODEL LIMIT [FDC-SEEK]: PCN is also where the head is. The head reaches
			// track 0 in these two cases, where a real one stays short of it.
			COMMAND_RECALIBRATE:
			begin
				if (~old_wr & wr & a0) begin
					ds0 <= din[0];
					int_state[din[0]] <= !drive_ready[din[0]];
					ncn[din[0]] <= 0;
					i_seek_start[din[0]] <= 1;
					int_st0[din[0]] <= !drive_ready[din[0]] ? ST0_SEEK_NOT_READY :
					                   pcn[din[0]] > 77 ? ST0_SEEK_NO_TRACK_0 : ST0_SEEK_END;
					i_seek_busy <= 3;
					state <= COMMAND_IDLE;
				end
			end

			COMMAND_SEEK:
			begin
				if (~old_wr & wr & a0) begin
					ds0 <= din[0];
					state <= COMMAND_SEEK_EXEC1;
				end
			end

			COMMAND_SEEK_EXEC1:
			if (~old_wr & wr & a0) begin
				i_seek_busy <= 3;
				if (drive_ready[ds0]) begin
					ncn[ds0] <= din;
					int_state[ds0] <= 0;
					int_st0[ds0] <= ST0_SEEK_END;
					i_seek_start[ds0] <= 1;
				end else begin
					int_st0[ds0] <= ST0_SEEK_NOT_READY;
					int_state[ds0] <= 1;
				end
				state <= COMMAND_IDLE;
			end

			COMMAND_READ_ID:
			begin
				state <= COMMAND_READ_ID1;
			end

			COMMAND_READ_ID1:
			if (~old_wr & wr & a0) begin
				ds0 <= din[0];
				hds <= din[2];
				status[0] <= 0;
				status[1] <= 0;
				status[2] <= 0;
				i_index_seen <= 0;
				i_id_seen <= 0;
				if (!drive_ready[din[0]]) begin
					status[0] <= 8'h48;
					state <= COMMAND_READ_RESULTS;
				end else begin
					m_status[UPD765_MAIN_RQM] <= 0;
					state <= COMMAND_READ_ID_SEARCH;
				end
			end

			COMMAND_READ_ID_SEARCH:
			begin
				if (head_moves && (sector_byte_pos[ds0][side] == SECTOR_SYNC1_END ||
				                   sector_byte_pos[ds0][side] == SECTOR_SYNC2_END + 1)) begin
					m_status[UPD765_MAIN_EXM] <= 1;
					m_status[UPD765_MAIN_DIO] <= 1;
				end
				if (id_passed) begin
					i_id_seen <= 1;
					if (!id_crc_bad) begin
						i_c <= id_c;
						i_h <= id_h;
						i_r <= id_r;
						i_n <= id_n;
						state <= COMMAND_READ_RESULTS;
					end
				end else if (index_passed) begin
					i_index_seen <= 1;
					if (i_index_seen) begin
						status[0] <= 8'h40;
						status[1] <= i_id_seen ? 8'h04 : 8'h01; //no data, missing address mark
						state <= COMMAND_READ_RESULTS;
					end
				end
			end

			COMMAND_READ_TRACK:
			begin
				state <= COMMAND_SETUP;
				{i_rtrack, i_write, i_rw_deleted} <= 3'b100;
			end

			COMMAND_WRITE_DATA:
			begin
				state <= COMMAND_SETUP;
				{i_rtrack, i_write, i_rw_deleted} <= 3'b010;
			end

			COMMAND_WRITE_DELETED_DATA:
			begin
				state <= COMMAND_SETUP;
				{i_rtrack, i_write, i_rw_deleted} <= 3'b011;
			end

			COMMAND_READ_DATA:
			begin
				state <= COMMAND_SETUP;
				{i_rtrack, i_write, i_rw_deleted} <= 3'b000;
			end

			COMMAND_READ_DELETED_DATA:
			begin
				state <= COMMAND_SETUP;
				{i_rtrack, i_write, i_rw_deleted} <= 3'b001;
			end

			// READ DATA, READ DELETED DATA, WRITE DATA, WRITE DELETED DATA and READ
			// TRACK share one sequence. Search for the ID in C, H, R and N, move its
			// data field, then step R. READ TRACK takes the sectors in track order
			// and only compares their IDs. ST1 and ST2 collect what happens.
			// MODEL LIMIT [FDC-SECTORS]: at R = EOT a multi-track command with an even
			// H changes head once, with H+1 and R = 1.
			// SCAN reads like READ DATA, but the CPU sends the bytes to compare. ST2
			// holds the verdict on the sector: SH (bit 3) while every byte is equal, SN
			// (bit 2) once one fails the condition. FF on either side is a mask. The
			// first sector without SN ends the command.
			COMMAND_RW_START:
			if (i_write & image_wp[ds0]) begin
				status[0] <= 8'h40;
				status[1] <= 8'h02; //not writeable
				state <= COMMAND_READ_RESULTS;
			end else begin
				m_status[UPD765_MAIN_RQM] <= 0;
				if (!image_trackinfo_dirty[ds0]) begin
					m_status[UPD765_MAIN_DIO] <= ~i_write & ~i_scan[2];
					if (i_rtrack) i_r <= 1;
					i_track_pos <= 0;
					i_index_seen <= 0;
					i_id_seen <= 0;
					state <= COMMAND_RW_SEARCH;
				end
			end

			// A search ends at the second index pulse.
			COMMAND_RW_SEARCH:
			if (id_passed) begin
				i_id_seen <= 1;
				if (i_rtrack ? (image_hfe[ds0] ? i_index_seen || i_track_pos != 0 :
				                i_current_sector_pos[ds0][side] == i_track_pos) : id_match)
					state <= COMMAND_RW_FOUND;
				else if (!i_rtrack && id_c != i_c) begin
					status[2][4] <= 1; //wrong cylinder
					if (id_c == 8'hff) status[2][1] <= 1; //bad cylinder
				end
			end else if (index_passed) begin
				i_index_seen <= 1;
				if (i_index_seen) begin
					status[0] <= 8'h40;
					if (i_id_seen) status[1][2] <= 1; //no data
					else status[1][0] <= 1; //missing address mark
					state <= COMMAND_READ_RESULTS;
				end
			end

			COMMAND_RW_FOUND:
			begin
				i_index_seen <= 0;
				i_id_seen <= 0;
				i_sector <= i_current_sector_pos[ds0][side];
				i_sector_size <= sector_length[ds0][side];
				i_seek_pos <= sector_offset[ds0][side];
				i_bytes_to_read <= TRANSFER_SIZE(i_n);
				i_timeout <= OVERRUN_TIMEOUT;
				i_weak_sector <= 0;
`ifdef U765_DEBUG
				chksum <= 0;
`endif
				status[2][4] <= 0;
				status[2][1] <= 0;
				if (i_rtrack && !id_match) status[1][2] <= 1;
				if (id_crc_bad) status[1][5] <= 1;
				if (no_data_field) begin
					status[1][0] <= 1; //missing address mark in data field
					status[2][0] <= 1;
				end
				if (no_data_field || (id_crc_bad && !i_rtrack)) begin
					status[0] <= 8'h40;
					state <= COMMAND_READ_RESULTS;
				end else if (image_hfe[ds0]) begin
					// Count cells so a change in density moves the
					// deadline with the field.
					i_timeout <= 43 * 16;
					state <= COMMAND_HFE_MARK;
				end else begin
					if (wrong_mark) status[2][6] <= 1;
					if (i_scan[2]) status[2][3:2] <= wrong_mark && i_sk ? 2'b01 : 2'b10;
					if (wrong_mark && i_sk) state <= COMMAND_RW_NEXT;
					else begin
						i_data_bad <= data_bad;
						// The list has room for 29 sectors.
						i_new_mark <= i_write && i_current_sector_pos[ds0][side] < 29 &&
						              {sector_st1[ds0][side], sector_st2[ds0][side]} != {9'd0, i_rw_deleted, 6'd0};
						m_status[UPD765_MAIN_EXM] <= 1;
						state <= COMMAND_RW_WEAK;
					end
				end
			end

			COMMAND_HFE_MARK:
			if (hfe_dam) begin
				if (hfe_deleted ^ i_rw_deleted) status[2][6] <= 1;
				if (i_scan[2]) status[2][3:2] <= hfe_deleted && i_sk ? 2'b01 : 2'b10;
				if ((hfe_deleted ^ i_rw_deleted) && i_sk) begin
					i_timeout <= 0; // no data CRC on a skipped field
					state <= COMMAND_RW_NEXT;
				end else begin
					m_status[UPD765_MAIN_EXM] <= 1;
					i_timeout <= 1024;
					state <= COMMAND_HFE_DATA;
				end
			end else if (hfe_id || !i_timeout) begin
				status[0] <= 8'h40;
				status[1][0] <= 1;
				status[2][0] <= 1;
				state <= COMMAND_READ_RESULTS;
			end else if (cell_valid) i_timeout <= i_timeout - 1'b1;

			// At 250 kbit/s a new byte arrives every 256 enables. Hold the
			// offered byte until the CPU takes it. CRC follows the entire field
			// even for N=0, where the CPU takes only 80 bytes.
			COMMAND_HFE_DATA:
			if (m_status[UPD765_MAIN_RQM] && (hfe_byte || hfe_end || !i_timeout)) begin
				status[0] <= 8'h40;
				status[1][4] <= 1;
				state <= COMMAND_READ_RESULTS;
			end else if (hfe_end || !i_timeout) begin
				if (!hfe_end || hfe_data_bad) begin
					status[1][5] <= 1;
					status[2][5] <= 1;
				end
				i_timeout <= {8'd0, i_gpl, 4'd0};
				state <= COMMAND_RW_NEXT;
			end else if (hfe_byte) begin
				i_timeout <= 1024;
				if (i_bytes_to_read) begin
					m_data <= hfe_data;
					m_status[UPD765_MAIN_RQM] <= 1;
					i_bytes_to_read <= i_bytes_to_read - 1'b1;
				end
			end else begin
				i_timeout <= i_timeout - 1'b1;
				if (m_status[UPD765_MAIN_RQM] && a0 && (i_scan[2] ? !old_wr && wr : !old_rd && rd)) begin
					m_status[UPD765_MAIN_RQM] <= 0;
					if (i_scan[2] && din != m_data && !(&din) && !(&m_data)) begin
						status[2][3] <= 0;
						if (!i_scan[1] || (i_scan[0] ? m_data < din : m_data > din)) status[2][2] <= 1;
					end
				end
			end

			// MODEL LIMIT [FDC-HFE]: after the data CRC, the next ID
			// must start beyond GPL bytes, even across the index.
			COMMAND_HFE_GAP:
			if (cell_valid) begin
				i_timeout <= i_timeout - 1'b1;
				if (i_timeout == 1) state <= COMMAND_RW_SEARCH;
			end

			COMMAND_RW_WEAK:
			if (image_edsk[ds0] &&
				(i_sector_size == { field_size, 1'b0 } || // 2 weak sectors
				(i_sector_size == ({ field_size, 1'b0 } + field_size)) || // 3 weak sectors
				(i_sector_size == { field_size, 2'b00 } ))) begin // 4 weak sectors
				//if sector data == 2,3,4x sector size, then handle multiple version of the same sector (weak sectors)
				//otherwise extra data is considered as GAP data
				if (i_weak_sector != next_weak_sector[ds0]) begin
					i_seek_pos <= i_seek_pos + field_size;
					i_sector_size <= i_sector_size - field_size;
					i_weak_sector <= i_weak_sector + 1'd1;
				end else begin
					next_weak_sector[ds0] <= next_weak_sector[ds0] + 1'd1;
					state <= COMMAND_RW_LOAD;
				end
			end else begin
				if (SPECCY_SPEEDLOCK_HACK & 
					 i_sector == 2 & !pcn[ds0] & ~hds & i_data_bad)
					next_weak_sector[ds0] <= next_weak_sector[ds0] + 1'd1;
				else begin
					next_weak_sector[ds0] <= 0;
				end
				state <= COMMAND_RW_LOAD;
			end

			// LOAD, TRANSFER and NEXT keep a sector request up until the arbiter has taken
			// it, which can wait for the other drive's Track-Info.

			//Read the LBA for the sector into the RAM
			COMMAND_RW_LOAD:
			if (!sd_busy_sector & sd_rd_sector == 2'b00 & sd_wr_sector == 2'b00) begin
				sd_rd_sector[ds0] <= 1;
				buff_addr <= i_seek_pos[8:0];
				buff_wait <= 1;
				state <= COMMAND_RW_TRANSFER;
			end else if (sd_busy_sector) begin
				sd_rd_sector <= 0;
				sd_wr_sector <= 0;
			end

			//Read from/write to Speccy
			COMMAND_RW_TRANSFER:
			if (!sd_busy_sector & sd_rd_sector == 2'b00 & sd_wr_sector == 2'b00) begin
				if (!i_bytes_to_read) begin
					//end of the current sector, mark or format, with i_seek_pos one past its last byte
					if (i_data_bad) begin
						status[1][5] <= 1;
						status[2][5] <= 1;
					end
					if (i_write && buff_addr && i_seek_pos <= image_size[ds0]) begin
						i_write_prev <= 0;
						sd_wr_sector[ds0] <= 1;
					end
					state <= i_format ? COMMAND_FORMAT_END : i_write ? COMMAND_RW_MARK : COMMAND_RW_NEXT;
				end else if (own_byte) begin
					buff_wr <= 1;
					buff_data_out <= !i_mark ? format_byte : i_seek_pos[0] ? {1'b0, i_rw_deleted, 6'd0} : 8'd0;
					state <= COMMAND_RW_STORED;
				end else if (!i_timeout) begin
					status[0] <= 8'h40;
					status[1][4] <= 1; //overrun
					state <= COMMAND_READ_RESULTS;
				end else if (~m_status[UPD765_MAIN_RQM]) begin
					/*if (i_byte_clk_en)*/ m_status[UPD765_MAIN_RQM] <= 1;
				end else if (~i_write & (i_scan[2] ? ~old_wr & wr : ~old_rd & rd) & a0 & ~buff_wait) begin
					if (i_scan[2] && din != buff_data_in && !(&din) && !(&buff_data_in)) begin
						status[2][3] <= 0;
						if (!i_scan[1] || (i_scan[0] ? buff_data_in < din : buff_data_in > din)) status[2][2] <= 1;
					end
					if (&buff_addr && i_sector_size) begin
						//sector continues on the next LBA
						state <= COMMAND_RW_LOAD;
					end
					//Speedlock: fuzz 'weak' sectors last bytes
					//weak sector is cyl 0, head 0, sector 2
					m_data <= (SPECCY_SPEEDLOCK_HACK &
								i_sector == 2 & !pcn[ds0] & ~hds &
								i_data_bad & !i_bytes_to_read[14:4]) ?
						 buff_data_in << next_weak_sector[ds0] : buff_data_in;

`ifdef U765_DEBUG
					chksum <= chksum + buff_data_in;
`endif

					m_status[UPD765_MAIN_RQM] <= 0;
					if (i_sector_size) begin
						i_sector_size <= i_sector_size - 1'd1;
						buff_addr <= buff_addr + 1'd1;
						buff_wait <= 1;
						i_seek_pos <= i_seek_pos + 1'd1;
					end
					i_bytes_to_read <= i_bytes_to_read - 1'd1;
					i_timeout <= OVERRUN_TIMEOUT;
				end else if (i_write & ~old_wr & wr & a0) begin
					buff_wr <= i_sector_size != 0; //an image may store less than the field
					buff_data_out <= din;
					if (i_format && &i_seek_pos[1:0]) i_r <= i_r + 1'd1; //one more sector
					i_timeout <= OVERRUN_TIMEOUT;
					m_status[UPD765_MAIN_RQM] <= 0;
					state <= COMMAND_RW_STORED;
				end else begin
					i_timeout <= i_timeout - 1'd1;
				end
			end else if (sd_busy_sector) begin
				sd_rd_sector <= 0;
				sd_wr_sector <= 0;
			end

			COMMAND_RW_STORED:
			begin
				if (i_sector_size) begin
					i_sector_size <= i_sector_size - 1'd1;
					buff_addr <= buff_addr + 1'd1;
					buff_wait <= 1;
					i_seek_pos <= i_seek_pos + 1'd1;
				end
				i_bytes_to_read <= i_bytes_to_read - 1'd1;
				if (&buff_addr && i_sector_size) begin
					//sector continues on the next LBA
					//so write out the current before reading the next
					if (i_seek_pos < image_size[ds0]) begin
						i_write_prev <= 1; // seek pos advanced to the next sector, but must write the previous
						sd_wr_sector[ds0] <= 1;
					end
					state <= COMMAND_RW_LOAD;
				end else begin
					state <= COMMAND_RW_TRANSFER;
				end
			end

			// A write gives the field a new address mark and CRC. The sector list has them
			// as ST1 and ST2, so the image and the loaded track need a change when they
			// differ. By now another sector can be under the head.
			COMMAND_RW_MARK:
			if (!sd_busy_sector && sd_rd_sector == 2'b00 && sd_wr_sector == 2'b00) begin
				state <= COMMAND_RW_NEXT;
				if (i_mark) begin
					i_mark <= 0;
					image_trackinfo_dirty[ds0] <= 1;
				end else if (i_new_mark) begin
					i_mark <= 1;
					i_seek_pos <= {block_offset[ds0][side], i_sector[4:0] + 5'd3, 3'd4};
					i_sector_size <= 2;
					i_bytes_to_read <= 2;
					state <= COMMAND_RW_LOAD;
				end
			end else if (sd_busy_sector) begin
				sd_rd_sector <= 0;
				sd_wr_sector <= 0;
			end

			//End of reading/writing sector, what's next?
			COMMAND_RW_NEXT:
			if (!sd_busy_sector && sd_rd_sector == 2'b00 && sd_wr_sector == 2'b00 &&
			    (image_hfe[ds0] || sector_byte_pos[ds0][side] >= sector_in_gap[ds0][side]))
			begin
`ifdef U765_DEBUG
				dbg_chksum <= chksum;
`endif
				state <= image_hfe[ds0] && i_timeout != 0 ? COMMAND_HFE_GAP : COMMAND_RW_SEARCH;
				if (~i_rtrack & status[2][5]) begin
					//data CRC error
					status[0] <= 8'h40;
					state <= COMMAND_READ_RESULTS;
				end else if (~i_rtrack & ~i_sk & status[2][6]) begin
					//the other address mark: a normal end after this sector
					state <= COMMAND_READ_RESULTS;
				end else if (i_scan[2] & ~status[2][2]) begin
					//the scan found its sector
					state <= COMMAND_READ_RESULTS;
				end else if (i_r != i_eot) begin
					i_r <= i_r + 1'd1 + i_alternate;
					i_track_pos <= !image_hfe[ds0] && i_track_pos + 1 >= i_current_track_sectors[ds0][side] ? 8'd0 : i_track_pos + 1'd1;
				end else if (i_mt & ~i_h[0]) begin
					hds <= ~hds;
					i_h[0] <= 1;
					i_r <= 1;
					i_track_pos <= 0;
				end else begin
					//end of cylinder
					status[0] <= 8'h40;
					status[1][7] <= 1;
					state <= COMMAND_READ_RESULTS;
				end
			end else if (sd_busy_sector) begin
				sd_rd_sector <= 0;
				sd_wr_sector <= 0;
			end

			COMMAND_FORMAT_TRACK:
			begin
				state <= COMMAND_FORMAT_SETUP;
				{i_format, i_rtrack, i_write, i_rw_deleted} <= 4'b1010;
			end

			COMMAND_FORMAT_SETUP:
			if (~old_wr & wr & a0) begin
				i_substate <= i_substate + 1'd1;
				case (i_substate)
					0: begin
							ds0 <= din[0];
							hds <= din[2];
						end
					1: i_n <= din;
					2: i_sc <= din;
					3: i_gpl <= din;
					default: begin
							i_d <= din;
							i_substate <= 0;
							status[0] <= 0;
							status[1] <= 0;
							status[2] <= 0;
							// HARDWARE VERIFIED [FDC-FORMAT-H]: for N=0..4, H reports the size in 128-byte units.
							i_h <= 8'd1 << i_n;
							i_r <= 0;
							if (!drive_ready[ds0]) begin
								status[0] <= 8'h48;
								state <= COMMAND_READ_RESULTS;
							end else
								state <= COMMAND_FORMAT_START;
						end
				endcase
			end

			// MODEL LIMIT [FDC-FORMAT]: a layout that does not fit in the image is
			// refused like a write-protected disk.
			COMMAND_FORMAT_START:
			begin
				m_status[UPD765_MAIN_RQM] <= 0;
				if (!image_trackinfo_dirty[ds0]) begin
					if (image_wp[ds0] || !format_fits) begin
						status[0] <= 8'h40;
						status[1] <= 8'h02; //not writeable
						state <= COMMAND_READ_RESULTS;
					end else if (index_passed) begin
						i_seek_pos <= {format_offset, 8'h14};
						i_sector_size <= 16'hEC + {format_halves, 7'd0};
						i_bytes_to_read <= 16'hEC + {format_halves, 7'd0};
						i_timeout <= OVERRUN_TIMEOUT;
						i_data_bad <= 0;
						m_status[UPD765_MAIN_EXM] <= 1;
						state <= COMMAND_RW_LOAD;
					end
				end
			end

			// The command ends at an index pulse. The drive then loads the new layout.
			COMMAND_FORMAT_END:
			if (!sd_busy_sector && sd_rd_sector == 2'b00 && sd_wr_sector == 2'b00) begin
				if (index_passed) begin
					image_trackinfo_dirty[ds0] <= 1;
					state <= COMMAND_READ_RESULTS;
				end
			end else if (sd_busy_sector) begin
				sd_rd_sector <= 0;
				sd_wr_sector <= 0;
			end

			COMMAND_SETUP:
			if (!old_wr & wr & a0) begin
				case (i_substate)
					0: begin
							ds0 <= din[0];
							hds <= din[2];
							i_substate <= 1;
						end
					1: begin
							i_c <= din;
							i_substate <= 2;
						end
					2:	begin
							i_h <= din;
							i_substate <= 3;
						end
					3: begin
							i_r <= din;
							i_substate <= 4;
						end
					4: begin
							i_n <= din;
							i_substate <= 5;
						end
					5: begin
							i_eot <= din;
							i_substate <= 6;
						end
					6:	begin
							i_gpl <= din;
							i_substate <= 7;
						end
					7: begin
							//DTL has no effect in MFM. SCAN has STP here
							i_alternate <= i_scan[2] && din == 2;
							i_substate <= 0;
							status[0] <= 0;
							status[1] <= 0;
							status[2] <= 0;
							if (!drive_ready[ds0]) begin
								status[0] <= 8'h48;
								state <= COMMAND_READ_RESULTS;
							end else
								state <= COMMAND_RW_START;
						end
				endcase
			end

			COMMAND_READ_RESULTS:
			begin
				m_status[UPD765_MAIN_RQM] <= 1;
				m_status[UPD765_MAIN_DIO] <= 1;
				m_status[UPD765_MAIN_EXM] <= 0;
				if (~old_rd & rd & a0) begin
					case (i_substate)
						0: begin
								m_data <= { status[0][7:3], hds, 1'b0, ds0 };
								i_substate <= 1;
							end
						1: begin
								m_data <= status[1];
								i_substate <= 2;
							end
						2: begin
								m_data <= status[2];
								i_substate <= 3;
							end
						3: begin
								m_data <= i_c;
								i_substate <= 4;
							end
						4: begin
								m_data <= i_h;
								i_substate <= 5;
							end
						5: begin
								m_data <= i_r;
								i_substate <= 6;
							end
						6: begin
								m_data <= i_n;
								state <= COMMAND_IDLE;
							end
						7: ;//not happen
					endcase
				end
			end

			COMMAND_INVALID:
			begin
				m_status[UPD765_MAIN_DIO] <= 1;
				status[0] <= 8'h80;
				state <= COMMAND_INVALID1;
			end

			COMMAND_INVALID1:
			if (~old_rd & rd & a0) begin
				state <= COMMAND_IDLE;
				m_data <= status[0];
			end

		endcase //status

	end

	// A media change drops everything read from the old image: a header scan
	// restarts, a Track-Info reload ends and an unsent request goes. It comes
	// last so that it wins over a step of those operations on the same clock.
	// A lookup needs no such care. It uses no SD, and the reload that follows the
	// new header discards its result. The head moves with or without a disk, so
	// a SEEK carries on and still reports its end.
	for(int i=0;i<2;i++) begin
		if(media_change[i]) begin
			image_wp[i] <= img_wp;
			image_size[i] <= img_size;
			image_scan_state[i] <= {2'b0, |img_size};
			image_hfe[i] <= 0;
			image_ready[i] <= 0;
			disk_changed[i] <= 1;
			if (seek_state[i] >= 3) seek_state[i] <= 0;
			next_weak_sector[i] <= 0;
			i_current_sector_pos[i] <= '{ 0, 0 };
			i_secinfo_valid[i] <= '{ 0, 0 };
			sd_rd_mount[i] <= 0;
			sd_rd_tinfo[i] <= 0;
			sd_rd_sector[i] <= 0;
			sd_wr_sector[i] <= 0;
		end
	end
end

endmodule

module u765_dpram #(parameter DATAWIDTH=8, ADDRWIDTH=12)
(
	input	                clock,

	input	[ADDRWIDTH-1:0] address_a,
	input	[DATAWIDTH-1:0] data_a,
	input	                wren_a,
	output reg [DATAWIDTH-1:0] q_a,

	input	[ADDRWIDTH-1:0] address_b,
	input	[DATAWIDTH-1:0] data_b,
	input	                wren_b,
	output reg [DATAWIDTH-1:0] q_b
);

logic [DATAWIDTH-1:0] ram[0:(1<<ADDRWIDTH)-1];

always_ff@(posedge clock) begin
	if(wren_a) begin
		ram[address_a] <= data_a;
		q_a <= data_a;
	end else begin
		q_a <= ram[address_a];
	end
end

always_ff@(posedge clock) begin
	if(wren_b) begin
		ram[address_b] <= data_b;
		q_b <= data_b;
	end else begin
		q_b <= ram[address_b];
	end
end

endmodule
