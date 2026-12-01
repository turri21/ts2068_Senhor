//--------------------------------------------------------------------------------------------------
// Timex Sinclair TS2068 for MiSTer
//
// Port of the MiST core (sorgelig) to MiSTer by replacing the IO-board wrapper
// with a MiSTer emu top. The Z80 / ULA / audio / SPI core is kept identical.
//--------------------------------------------------------------------------------------------------
module emu
(
    `include "sys/emu_ports.vh"
);

/////// Default values for ports not used in this core /////////

assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SDRAM_DQ, SDRAM_A, SDRAM_BA, SDRAM_CLK, SDRAM_CKE, SDRAM_DQML, SDRAM_DQMH, SDRAM_nWE, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nCS} = 'Z;

`ifdef MISTER_DUAL_SDRAM
assign {SDRAM2_CLK, SDRAM2_A, SDRAM2_BA, SDRAM2_nCS, SDRAM2_nCAS, SDRAM2_nRAS, SDRAM2_nWE} = 0;
assign SDRAM2_DQ = 'Z;
`endif

assign {DDRAM_CLK, DDRAM_BURSTCNT, DDRAM_ADDR, DDRAM_DIN, DDRAM_BE, DDRAM_RD, DDRAM_WE} = '0;

assign VGA_SL = 0;
assign VGA_F1 = 0;
assign VGA_SCALER  = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

assign BUTTONS = 0;

////////////////////////////////////////////////////////////////////

`include "build_id.v"

localparam CONF_STR = {
    "TS2068;;",
    "-;",
    "F1,ROM,Load ROM;",
    "F2,DCK,Load DCK;",
    "F3,TZX,Load TZX;",
    "F4,TAP,Load TAP;",
    "-;",
    "O[3],Model,PAL,NTSC;",
    "O[4],DivMMC,Off,On;",
    "O[5],Tape audio,On,Off;",
    "-;",
    "T[1],NMI;",
    "T[2],Remove DCK;",
    "T[0],Reset;",
    "R[0],Reset and close OSD;",
    "V,v",`BUILD_DATE
};

wire forced_scandoubler;
wire   [1:0] buttons;
wire [127:0] status;
wire  [10:0] ps2_key;
wire  [31:0] joystick_0;
wire  [31:0] joystick_1;

wire        ioctl_download;
wire  [15:0] ioctl_index;
wire        ioctl_wr;
wire  [26:0] ioctl_addr;
wire   [7:0] ioctl_dout;
wire        ioctl_wait;

assign ioctl_wait = 0;

wire        ps2_kbd_clk_out;
wire        ps2_kbd_data_out;

hps_io #(.CONF_STR(CONF_STR), .PS2DIV(2000)) hps_io
(
    .clk_sys(clk_sys),
    .HPS_BUS(HPS_BUS),
    .EXT_BUS(),

    .forced_scandoubler(forced_scandoubler),

    .buttons(buttons),
    .status(status),
    .status_menumask(0),

    .ps2_key(ps2_key),
    .ps2_kbd_clk_out(ps2_kbd_clk_out),
    .ps2_kbd_data_out(ps2_kbd_data_out),

    .joystick_0(joystick_0),
    .joystick_1(joystick_1),

    .ioctl_download(ioctl_download),
    .ioctl_index(ioctl_index),
    .ioctl_wr(ioctl_wr),
    .ioctl_addr(ioctl_addr),
    .ioctl_dout(ioctl_dout),
    .ioctl_wait(ioctl_wait)
);

/////// Clocks /////////

wire model = status[3];

wire clk_sys;
wire clk_112; // 112.000 MHz (unused)
wire power;
pll pll
(
    .refclk(CLK_50M),
    .rst(0),
    .outclk_0(clk_112), // 112.000 MHz (unused)
    .outclk_1(clk_sys), // 56.000 MHz
    .locked(power)
);

reg[3:0] ce;
reg[2:0] power_low;
always @(negedge clk_sys) begin
    if(!power) begin
        if(&power_low) ce <= 4'd0;          // sustained lock loss: reset
        else power_low <= power_low + 1'd1; // brief dip: hold ce phase
    end else begin
        power_low <= 3'd0;
        ce <= ce + 4'd1;
    end
end

wire ne14M = ce[1:0] == 3;
wire ne7M0 = ce[2:0] == 7;
wire pe7M0 = ce[2:0] == 3;
wire ne3M5 = ce[3:0] == 15;
wire pe3M5 = ce[3:0] == 7;

/////// Keyboard /////////

wire      strb;
wire[7:0] code;

ps2k ps2k(clk_sys, ps2_kbd_clk_out, ps2_kbd_data_out, strb, code);

wire[4:0] col;
wire[7:0] row;
wire play;
wire stop;
wire F5;
wire F9;
wire F1;
wire F2;
wire F3;

matrix matrix(clk_sys, strb, code, row, col, play, stop, F5, F9, F1, F2, F3);

/////// Joystick /////////

wire[7:0] joy1 = joystick_0[7:0];
wire[7:0] joy2 = joystick_1[7:0];

/////// ioctl download /////////

wire romE = ioctl_download && ioctl_index == 1;
wire dckE = ioctl_download && ioctl_index == 2;
wire tzxE = ioctl_download && ioctl_index == 3;
wire tapE = ioctl_download && ioctl_index == 4;
wire tapeE = tzxE || tapE;

reg[26:0] ioctl_sz;
always @(posedge clk_sys) if(ioctl_download && ioctl_wr) ioctl_sz <= ioctl_addr + 1'b1;

/////// Memory /////////

wire[13:0] va;
wire[7:0]  vd;
wire[15:0] memA;
wire[7:0]  memD;
wire[7:0]  memQ;
wire       memB;
wire[7:0]  memM;
wire       memR;
wire       memW;
wire       mapped;
wire       ramcs;
wire[3:0]  page;

wire[7:0] homeQ;
dprfm #(64, "../ts2068/rom/tc2068-0.mif") home
(
    clk_sys,
    {2'b01, va},
    vd,
    clk_sys,
    romE ? ioctl_addr[15:0] : memA,
    romE ? ioctl_dout : memD,
    homeQ,
    romE ? ioctl_wr : memW && memA[15:13] >= 2 && !memM[memA[15:13]]
);

wire[7:0] extdQ;
romm #(8, "../ts2068/rom/tc2068-1.mif") extd(clk_sys, memA[12:0], extdQ);

wire[7:0] dromQ;
romm #(8, "../ts2068/rom/esxdos.mif") drom(clk_sys, memA[12:0], dromQ);

wire[7:0] dramQ;
ram #(128) dram(clk_sys, {page, memA[12:0]}, memD, dramQ, memW && memA[15:13] == 1 && mapped);

reg docked = 0;
always @(posedge clk_sys) begin
    if(status[2]) docked <= 0;
    else if(dckE && ioctl_wr) docked <= 1;
end

// DCK header: byte 0 = bank ID, bytes 1..8 = chunk descriptors
// (0=none, 1=RAM, 2=ROM, 3=RAM+image). Latched during the first 9 writes.
reg[7:0] dckBank;
reg[7:0] dckCh0, dckCh1, dckCh2, dckCh3, dckCh4, dckCh5, dckCh6, dckCh7;
always @(posedge clk_sys) begin
    if(dckE && ioctl_wr && ioctl_addr[15:0] < 16'd9) begin
        case(ioctl_addr[2:0])
            3'd0: dckBank <= ioctl_dout;
            3'd1: dckCh0 <= ioctl_dout;
            3'd2: dckCh1 <= ioctl_dout;
            3'd3: dckCh2 <= ioctl_dout;
            3'd4: dckCh3 <= ioctl_dout;
            3'd5: dckCh4 <= ioctl_dout;
            3'd6: dckCh5 <= ioctl_dout;
            3'd7: dckCh6 <= ioctl_dout;
        endcase
    end
end
always @(posedge clk_sys) if(dckE && ioctl_wr && ioctl_addr[15:0] == 16'd8) dckCh7 <= ioctl_dout;

wire[7:0] dckMask = {dckCh7[1], dckCh6[1], dckCh5[1], dckCh4[1], dckCh3[1], dckCh2[1], dckCh1[1], dckCh0[1]};

// lowest / highest chunk carrying an image (combinational from the header)
reg[2:0] dckBaseComb;
always @* begin
    casez(dckMask)
        8'b???????1: dckBaseComb = 3'd0;
        8'b??????10: dckBaseComb = 3'd1;
        8'b?????100: dckBaseComb = 3'd2;
        8'b????1000: dckBaseComb = 3'd3;
        8'b???10000: dckBaseComb = 3'd4;
        8'b??100000: dckBaseComb = 3'd5;
        8'b?1000000: dckBaseComb = 3'd6;
        default:     dckBaseComb = 3'd7;
    endcase
end
reg[2:0] dckTopComb;
always @* begin
    casez(dckMask)
        8'b1???????: dckTopComb = 3'd7;
        8'b01??????: dckTopComb = 3'd6;
        8'b001?????: dckTopComb = 3'd5;
        8'b0001????: dckTopComb = 3'd4;
        8'b00001???: dckTopComb = 3'd3;
        8'b000001??: dckTopComb = 3'd2;
        8'b0000001?: dckTopComb = 3'd1;
        default:     dckTopComb = 3'd0;
    endcase
end

// A 9-byte DCK header is present iff the file size's low nibble is 9.  The
// image is stored linearly at dock[0..] and the CPU read address is offset so
// the image appears at the chunk(s) declared in the header.
reg dckHead = 0;
reg was_dck = 0;
reg[2:0] dckBase = 0;
reg[2:0] dckTop = 0;
always @(posedge clk_sys) begin
    was_dck <= dckE;
    if(status[2]) begin
        dckHead <= 0;
        dckBase <= 0;
        dckTop <= 0;
    end
    else if(!ioctl_download && was_dck) begin
        dckHead <= ioctl_sz[3:0] == 9;
        if(ioctl_sz[3:0] == 9) begin
            dckBase <= dckBaseComb;
            dckTop  <= dckTopComb;
        end
        else begin
            dckBase <= 0;
            dckTop  <= (ioctl_sz - 1'b1) >> 13;
        end
    end
end

wire[15:0] dckAdj = dckHead ? (16'd9 - {dckBase, 13'd0}) : 16'd0;
wire[15:0] dockA = dckE ? ioctl_addr[15:0] : (docked ? memA + dckAdj : memA);

wire[7:0] dockQ;
ram #(64) dock(clk_sys, dockA, ioctl_dout, dockQ, dckE && ioctl_wr);

wire[7:0] memB0 = memA[15:13] >= dckBase && memA[15:13] <= dckTop && docked ? dockQ : 8'hFF;
wire[7:0] memB1 = memA[15:13] <= 0 ? extdQ : 8'hFF;

assign memQ = memA[15:14] == 0 && mapped ? (ramcs ? dramQ : dromQ)
             : memM[memA[15:13]] ? (memB ? memB1 : memB0)
             : homeQ;

/////// Tape /////////

wire reset = power && F9 && !romE && !dckE && !(status[0] | RESET);
wire nmi = (F5 && !status[1]) || mapped;
wire motor;
wire rfsh;

reg[24:0] tapeSize;
always @(posedge clk_sys) if(tapeE && ioctl_wr) tapeSize <= ioctl_addr[24:0] + 1'b1;

wire[7:0]  ramQ;
wire[24:0] tapeAddr;
wire       tapeReq;
ram #(128) tapram(clk_sys, tapeE ? ioctl_addr[16:0] : tapeAddr[16:0], ioctl_dout, ramQ, tapeE && ioctl_wr);

// A tape (TZX/TAP) is "ready" once its OSD download finishes. tape_mode holds
// the type of the last loaded file so the player stays reset for TAP and runs
// for TZX.
reg[1:0]  tape_mode;
reg       tape_ready;
reg       was_tape_dl;
always @(posedge clk_sys) begin
	was_tape_dl <= tapeE;
	// reset is active-low (T80 RESET_n): low while the machine is held in
	// reset, high during normal operation.
	if(!reset) begin
		tape_ready <= 1'b0;
		tape_mode  <= 2'b00;
	end else begin
		if(ioctl_download && tzxE) tape_mode <= 2'b10;
		else if(ioctl_download && tapE) tape_mode <= 2'b00;
		if(ioctl_download && tapeE) tape_ready <= 1'b0;
		else if(!ioctl_download && was_tape_dl) tape_ready <= 1'b1;
	end
end

// stdload: while the machine is running its cassette loader (the tc2068-0 ROM
// region 0x0A02..0x0A81) or has its tape motor switched on (OUT (FB),04), the
// tape player is un-paused. This auto-starts playback whenever the machine
// wants the tape, whichever order the file and LOAD "" happen in.
wire in_loader = memR && !mapped && (memA >= 16'h0A02 && memA <= 16'h0A81);

wire tapeActive;
wire tapeVin;

ts_tape tape
(
	.clk_sys(clk_sys),
	.ce(pe3M5),
	.stdload(in_loader || motor),
	.pause(F1 || !stop),
	.prev(F2 || !play),
	.next(F3),
	.active(tapeActive),
	.audio_out(tapeVin),
	.tape_ready(tape_ready),
	.tape_mode(tape_mode),
	.tape_size(tapeSize),
	.buff_rd_en(~rfsh),
	.buff_rd(tapeReq),
	.buff_addr(tapeAddr),
	.buff_din(ramQ)
);

// Gate the machine's EAR on tape activity: the loader reads idle (1) whenever
// the tape is paused or exhausted, and follows the tape signal while it plays
// (including the silent pause blocks between TZX blocks).
wire ear = tapeActive ? tapeVin : 1'b1;
wire tape_mute = status[5] & tapeActive;
wire[11:0] tape_audio = !status[5] & tapeActive ? (tapeVin ? 12'd2048 : 12'd0) : 12'd0;

/////// Core /////////

wire hsync;
wire vsync;
wire r;
wire g;
wire b;
wire i;
wire de;
wire vc;
wire irq;
wire[14:0] left;
wire[14:0] right;
wire sdcCs;
wire sdcCk;
wire sdcMosi;
wire sdcMiso;

ts ts
(
    .model(model),
    .divmmc(status[4]),
    .clock(clk_sys),
    .ne14M(ne14M),
    .ne7M0(ne7M0),
    .pe7M0(pe7M0),
    .ne3M5(ne3M5),
    .pe3M5(pe3M5),
    .reset(reset),
    .rfsh(rfsh),
    .nmi(nmi),
    .va(va),
    .vd(vd),
    .memA(memA),
    .memD(memD),
    .memQ(memQ),
    .memB(memB),
    .memM(memM),
    .memR(memR),
    .memW(memW),
    .mapped(mapped),
    .ramcs(ramcs),
    .page(page),
    .hsync(hsync),
    .vsync(vsync),
    .r(r),
    .g(g),
    .b(b),
    .i(i),
    .de(de),
    .vc(vc),
    .irq(irq),
    .ear(ear),
    .motor(motor),
    .tape_mute(tape_mute),
    .left(left),
    .right(right),
    .col(col),
    .row(row),
    .joy1(joy1),
    .joy2(joy2),
    .sdcCs(sdcCs),
    .sdcCk(sdcCk),
    .sdcMosi(sdcMosi),
    .sdcMiso(sdcMiso)
);

/////// Video /////////

assign CLK_VIDEO = clk_sys;
assign CE_PIXEL  = ne7M0;

reg rv_r;
reg rv_g;
reg rv_b;
reg rv_i;
reg rv_hs;
reg rv_vs;
reg rv_de;
always @(posedge clk_sys) begin
	rv_r  <= r;
	rv_g  <= g;
	rv_b  <= b;
	rv_i  <= i;
	rv_hs <= hsync;
	rv_vs <= vsync;
	rv_de <= de;
end

assign VGA_HS = rv_hs;
assign VGA_VS = rv_vs;

// The VDU outputs de = high hCount 0..319, low 320..415 (hblank), high
// 416..447 (a 32px trailing block that merges into the next line's 0..319).
// ascal measures each contiguous de-high run and latches the 32px trailing
// block as the line width at the frame boundary (i_himax=32), flickering the
// auto-size and corrupting the captured frame. Rebuild a clean, contiguous
// 320px window (hCount 0..319) using hsync (rises at hCount=335) and the 1:1
// pixel clock. Gating with rv_de keeps vblank lines blank and avoids cropping
// the first active line after vblank. The run must start at hCount 0: a run
// beginning at 416 leaves a standalone 32px run at the frame boundary (vblank
// starts at vCount 248) which re-triggers the i_himax flicker.
//
// In that window the 256px display sits at the left edge (0..255) with the
// 64px right border (256..319) trailing, so the picture looks shifted left.
// The real 32px left border (hCount 416..447) is emitted just before hCount 0
// each line, so delaying the pixel stream by 20 pixels yields a near-centered
// line: [20px left border][256px display][44px right border], nudged left of
// the 32px symmetric center. During blanking (rv_de=0) the delay registers are
// held so the first active line's left border is filled with the last border
// color instead of the black the VDU emits during vblank (which otherwise
// shows up as a black bar at the top-left corner).
reg  [8:0] vd_cpt = 9'd448;
reg        vd_hs_d;
always @(posedge clk_sys) begin
	vd_hs_d <= rv_hs;
	if(rv_hs && !vd_hs_d) vd_cpt <= 9'd335;
	else if(ne7M0) vd_cpt <= (vd_cpt == 9'd447) ? 9'd0 : vd_cpt + 1'd1;
end
wire vd_de = (vd_cpt < 9'd320) && rv_de;
assign VGA_DE = vd_de;

reg [19:0] d_r, d_g, d_b, d_i;
always @(posedge clk_sys) begin
	if(ne7M0) begin
		if(rv_de) begin
			d_r <= {d_r[18:0], rv_r};
			d_g <= {d_g[18:0], rv_g};
			d_b <= {d_b[18:0], rv_b};
			d_i <= {d_i[18:0], rv_i};
		end
	end
end

assign VGA_R = {4{d_r[19], d_r[19]&d_i[19]}};
assign VGA_G = {4{d_g[19], d_g[19]&d_i[19]}};
assign VGA_B = {4{d_b[19], d_b[19]&d_i[19]}};

assign VIDEO_ARX = 12'd4;
assign VIDEO_ARY = 12'd3;

/////// Audio /////////

assign AUDIO_L = {1'b0, left} + {4'd0, tape_audio};
assign AUDIO_R = {1'b0, right} + {4'd0, tape_audio};
assign AUDIO_S = 0;
assign AUDIO_MIX = 0;

/////// SD-SPI /////////

assign SD_SCK  = sdcCk;
assign SD_MOSI = sdcMosi;
assign SD_CS   = sdcCs;
assign sdcMiso = SD_MISO;

assign LED_USER  = 0;
assign LED_POWER = 0;
assign LED_DISK  = 0;

endmodule