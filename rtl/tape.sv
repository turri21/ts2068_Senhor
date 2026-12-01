//
// tape.v / tape.sv — tape implementation for the TS2068 MiSTer core
//
// Ported from the ZX Spectrum MiSTer core (Till Harbaum / Sorgelig / György
// Szombathelyi). This feeds a TAP/TZX file from the ioctl-loaded buffer to the
// tzxplayer, generates the cassette signal, and auto-plays when the machine
// runs its cassette loader.
//
// Copyright (c) 2014 Till Harbaum <till@harbaum.org>
//
// TAP format addition and turbo loading. Copyright (c) 2016 Sorgelig.

module tape
(
	input         clk_sys,
	input         ce,

	input         mode48k,
	input         turbo,
	input         byte_wait,
	output reg    byte_ready,
	output  [7:0] dout,

	input         pause,
	input         prev,
	input         next,
	output reg    active,
	output reg    available,

	input         tape_ready,
	input   [1:0] tape_mode, //0 - TAP, 1 - CSW, 2 - TZX
	input  [24:0] tape_size,
	input         stdload,
	input         req_hdr,

	output reg    audio_out,

	input         rd_en,
	output        rd,
	output reg [24:0] addr,
	input   [7:0] din
);

localparam  CLOCK = 32'd3500000;

tzxplayer #(.TZX_MS(CLOCK/1000)) tzxplayer
(
	.clk(clk_sys),
	.ce(ce),
	.tzx_req(tzx_req),
	.tzx_ack(tzx_ack),
	.loop_start(tzx_loop_start),
	.loop_next(tzx_loop_next),
	.stop(tzx_stop),
	.stop48k(tzx_stop48k),
	.restart_tape(~tape_ready || tape_mode != 2'b10 || rewind_pulse),
	.host_tap_in(din_r),
	.cass_read(tzx_audio),
	.cass_motor(!play_pause && tape_mode == 2'b10)
);

assign rd   = rd_req & rd_en;
assign dout = data;

reg  [24:0] read_cnt;
reg         read_done;
reg   [7:0] data;
reg         rd_req;
reg  [24:0] size;
reg         play_pause;
reg  [7:0]  din_r;
wire        tzx_audio;
wire        tzx_req;
reg         tzx_ack;
wire        tzx_loop_start;
wire        tzx_loop_next;
wire        tzx_stop;
wire        tzx_stop48k;

reg         rewind_pulse;   // one-shot: reset the TZX player on a rewind

always @(posedge clk_sys) begin
	reg old_pause, old_prev, old_next, old_ready, old_rden;

	reg [24:0] blk_list[128];
	reg [15:0] blocksz;
	reg  [5:0] hdrsz;
	reg [15:0] pilot;
	reg [12:0] tick;
	reg  [7:0] state;
	reg [31:0] bitcnt;
	reg [31:0] timeout;
	reg [15:0] freq;
	reg  [2:0] reload32;
	reg [31:0] clk_play_cnt;
	reg        blk_type;
	reg        skip;
	reg        turboskip;
	reg        auto_blk;
	reg  [6:0] blk_num;
	reg        blk_pending;
	reg        old_stdload;
	reg        old_read_done;
	reg [24:0] tzx_loop_addr;
	reg        rewind_on_load;
	integer i;

	old_rden <= rd_en;

	if(~rd_en) begin
		if(rd_req) begin
			if(old_rden) begin
				if(~read_done) begin
					din_r <= din;
					read_done <= 1;
				end
				rd_req <= 0;
			end
		end else begin
			rd_req <= ~read_done;
		end
	end

	active <= !play_pause && read_cnt;
	available <= |read_cnt;

	old_ready <= tape_ready;
	if(tape_ready & ~old_ready) begin
		// A freshly downloaded file is rewound to the start and started, so
		// LOAD "" picks up the beginning of the tape in either order: if the
		// machine is already waiting in its loader the tape feeds it at once,
		// and if it starts the loader later (rewind_on_load) it gets rewound
		// to the start again.
		read_cnt <= tape_size;
		addr <= 0;
		size <= tape_size;
		blk_list[0] <= tape_size;
		play_pause <= 0;
		rewind_on_load <= 1;
		auto_blk   <= 0;
		if((tape_mode == 2'b01) && tape_size) begin
			// CSW
			hdrsz <= 32;
			read_done <= 0;
		end
		if(tape_mode == 2'b10 && tape_size > 25'd10) begin
			blk_list[1] <= tape_size - 25'd10;
		end
	end

	// supply TZX data
	old_read_done <= read_done;
	if (tape_ready && tape_mode == 2'b10) begin
		audio_out <= tzx_audio;
		if(tzx_stop | (mode48k & tzx_stop48k)) play_pause <= 1;
		if(tzx_loop_start) tzx_loop_addr <= addr;
		if(tzx_loop_next) begin
			addr <= tzx_loop_addr;
			read_cnt <= read_cnt + (addr - tzx_loop_addr);
		end
		if(~old_read_done & read_done) begin
			tzx_ack <= tzx_req;
			read_cnt <= read_cnt - 1'd1;
			addr <= addr + 1'b1;
		end else if (read_cnt && read_done && (tzx_req ^ tzx_ack)) begin
			read_done <= 0;
		end

		old_prev <= prev;
		if(prev & ~old_prev) begin
			play_pause <= 0;
			if(blk_pending & (blk_num >= 1)) begin
				addr     <= size - blk_list[blk_num];
				read_cnt <= blk_list[blk_num];
				blk_num  <= blk_num - 1'b1;
			end else if(~blk_pending & (blk_num >= 2)) begin
				addr     <= size - blk_list[blk_num - 1'b1];
				read_cnt <= blk_list[blk_num - 1'b1];
				blk_num  <= blk_num - 2'd2;
			end else begin
				addr     <= size - blk_list[1];
				read_cnt <= blk_list[1];
				blk_num  <= 0;
			end
			blk_pending <= 1;
			rd_req    <= 0;
			read_done <= 0;
		end

		old_next <= next;
		if(next & ~old_next) begin
			play_pause     <= 0;
		end
	end

	if(~tape_ready) begin
		old_stdload<= 0;
		read_cnt   <= 0;
		read_done  <= 1;
		play_pause <= 1;
		hdrsz    <= 0;
		state    <= 0;
		reload32 <= 0;
		bitcnt   <= 1;
		blk_type <= 0;
		skip     <= 0;
		turboskip <= 0;
		auto_blk <= 0;
		for(i=0;i<128;i=i+1) blk_list[i] <= 25'd0;
		blk_num  <= 0;
		blk_pending <= 0;
		rd_req   <= 0;
		audio_out<= 1;
		rewind_pulse <= 0;
	end else if(ce) begin

		old_stdload <= stdload;
		rewind_pulse <= 0;
		// First loader entry after a download: rewind to the start so LOAD ""
		// gets the beginning of the tape (it may have auto-played since the
		// download finished). Only the first entry after a download rewinds,
		// so subsequent LOAD ""s on multi-part tapes continue where the tape is.
		if(rewind_on_load && stdload && ~old_stdload) begin
			addr <= 0;
			read_cnt <= size;
			state <= 0;
			tick <= 0;
			hdrsz <= 0;
			rewind_pulse <= 1;
			rewind_on_load <= 0;
		end
		// Running the machine's loader wins over a manual pause: clear the
		// pause-latch so the tape auto-starts (the loader can only work if the
		// tape is feeding it).
		if(stdload & auto_blk) auto_blk <= 0;
		if((stdload | turbo) & ~auto_blk) play_pause <= 0;

		old_pause <= pause;
		if(pause & ~old_pause & ~turbo) begin
			play_pause <= ~play_pause;
			auto_blk <= ~play_pause;
		end

		case (tape_mode)
		2'b00: begin // TAP file
			if(hdrsz && read_done) begin
				read_done <= 0;
				if(hdrsz == 2) blocksz[7:0] <= din_r;
					else blocksz[15:8] <= din_r;
				hdrsz <= hdrsz - 1'b1;
				read_cnt <= read_cnt - 1'b1;
				addr <= addr + 1'b1;
			end

			if(!play_pause & (read_cnt || state)) begin
				if(tick) begin
					tick <= tick - 1'b1;
					if(tick == 1) audio_out <= ~audio_out;
				end else begin
					case(state)
						0: begin  //new block
								hdrsz <= 2;
								read_done <= 0;
								pilot <= turbo ? 16'd20 : 16'd3220;
								timeout <= 3500000;
								state <= state + 1'b1;
							end
						1: begin  //tone
								if(skip) begin
									if(!hdrsz && read_done) begin
										blk_type <= din_r[7];
										state <= 4;
									end
								end else begin
									if(pilot) begin
										tick <= 2168;
										pilot <= pilot - 1'b1;
									end else begin
										blk_type <= din_r[7];
										if(~din_r[7] & ~turbo) pilot <= 4844;
										state <= state + 1'b1;
										if(req_hdr & (din_r != 0)) begin
											state <= 4;
											skip  <= 1;
										end
									end
								end
							end
						2: begin
								if(pilot) begin
									tick  <= 2168;
									pilot <= pilot - 1'b1;
								end else begin
									tick  <= 667;
									state <= state + 1'b1;
								end
							end
						3: begin
								tick <= 735;
								state <= state + 1'b1;
							end
						4: begin  //data
								if(blocksz) begin
									if(read_done) begin
										read_done <= 0;
										data <= din_r;
										read_cnt <= read_cnt - 1'b1;
										addr <= addr + 1'b1;
										bitcnt <= 8;
										if(skip || turboskip) begin
											blocksz <= blocksz - 1'b1;
											timeout <= 0;
										end else begin
											state <= state + 1'b1;
											if(turbo) state <= 7;
										end
									end
								end else begin
									turboskip <= 0;
									if(!read_cnt || !timeout) begin
										if(blk_type && read_cnt) begin
											blk_num <= blk_num + 1'b1;
											blk_list[blk_num + 1'b1] <= read_cnt;
											play_pause <= ~skip;
											auto_blk <= 0;
											skip <= 0;
										end
										blk_type <= 0;
										state <= 0;
									end else begin
										timeout <= timeout - 1'b1;
									end
								end
							end
						5: begin
							if(bitcnt) begin
								if(data[7]) tick <= 1710;
									else tick <= 855;
								state <= state + 1'b1;
							end else begin
								blocksz <= blocksz - 1'b1;
								state <= state - 1'b1;
							end
						end
						6: begin
							if(data[7]) tick <= 1710;
								else tick <= 855;
							data   <= {data[6:0], 1'b0};
							bitcnt <= bitcnt - 1'b1;
							state  <= state - 1'b1;
						end
						7: begin //turbo mode
							if(byte_wait) begin
								byte_ready <= 1;
								state <= state + 1'b1;
							end else if (!turbo) begin
								//skip to the block's end if the Speccy
								//already finished loading
								turboskip <= 1;
								blocksz <= blocksz - 1'b1;
								state <= 4;
							end
						end
						8: begin
							if(!byte_wait) begin
								byte_ready <= 0;
								blocksz <= blocksz - 1'b1;
								state <= 4;
							end
						end
						default:;
					endcase
				end
			end

			old_prev <= prev;
			if(prev & ~old_prev & ~turbo) begin
				play_pause <= 0;
				auto_blk   <= 0;
				if((state>3) || !blk_num) begin
					read_cnt <= blk_list[blk_num];
					addr <= size - blk_list[blk_num];
				end else begin
					blk_num  <= blk_num - 1'b1;
					read_cnt <= blk_list[blk_num - 1'b1];
					addr <= size - blk_list[blk_num - 1'b1];
				end
				state <= 0;
				tick <= 0;
			end

			old_next <= next;
			if(next & ~old_next & ~turbo) begin
				play_pause <= 0;
				auto_blk   <= 0;
				skip <= 1;
				tick <= 0;
			end
		end

		2'b01: begin // CSW file

			if(old_stdload & ~stdload) play_pause <= 1;

			if(hdrsz && read_done) begin
				if(hdrsz == 7) freq[ 7:0] <= din_r;
				if(hdrsz == 6) freq[15:8] <= din_r;
				read_done <= 0;
				read_cnt  <= read_cnt - 1'd1;
				addr <= addr + 1'b1;
				hdrsz <= hdrsz - 1'd1;
			end

			if(!hdrsz && read_cnt && !play_pause) begin
				if((bitcnt <= 1) || (reload32 != 0)) begin

					if(read_done) begin
						if(reload32 != 0) begin
							bitcnt   <= {din_r, bitcnt[31:8]};
							reload32 <= reload32 - 1'd1;
						end else begin
							if(din_r != 0) bitcnt <= {24'd0, din_r};
								else reload32 <= 4;

							audio_out <= ~audio_out;
						end

						read_done <= 0;
						read_cnt  <= read_cnt - 1'd1;
						addr <= addr + 1'b1;
					end
				end else begin
					clk_play_cnt <= clk_play_cnt + freq;
					if(clk_play_cnt > CLOCK) begin
						clk_play_cnt <= clk_play_cnt - CLOCK;
						bitcnt <= bitcnt - 1'd1;
					end
				end
			end
		end

		default: ;

		endcase
	end
end

endmodule

//////////////////////////////////////////////////////////////////////////

// TS2068 wrapper: wires the machine's tape-loader execution (stdload) and the
// OSD keypad to the generic tape player. Playback auto-starts when a file
// finishes downloading (tape_ready) and is kept running while the machine runs
// its cassette loader (the tc2068-0 ROM region 0x0A02-0x0A81 / motor on).

module ts_tape
(
	input         clk_sys,
	input         ce,

	input         stdload,     // machine is executing the tape loader (window)
	input         pause,       // F1 / PgDown: pause/resume
	input         prev,        // F2 / PgUp: rewind (previous block)
	input         next,        // F3: next block

	output        active,
	output        available,
	output        audio_out,

	input         tape_ready,
	input   [1:0] tape_mode,
	input  [24:0] tape_size,

	input         buff_rd_en,
	output        buff_rd,
	output [24:0] buff_addr,
	input   [7:0] buff_din
);

tape tape
(
	.clk_sys(clk_sys),
	.ce(ce),
	.mode48k(1'b0),
	.turbo(1'b0),
	.byte_wait(1'b0),
	.pause(pause),
	.prev(prev),
	.next(next),
	.active(active),
	.available(available),
	.audio_out(audio_out),
	.tape_ready(tape_ready),
	.tape_mode(tape_mode),
	.tape_size(tape_size),
	.stdload(stdload),
	.req_hdr(1'b0),
	.rd_en(buff_rd_en),
	.rd(buff_rd),
	.addr(buff_addr),
	.din(buff_din)
);

endmodule