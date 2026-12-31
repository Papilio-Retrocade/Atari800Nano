// rv_sys.v - PicoRV32 drive controller for the Atari 800XL on the Papilio Retrocade.
//
// Runs the SIO disk drive firmware (D1:-D4: ATR/XFD, XEX, cartridge loading, PBI fast disk). It replaces
// the Tang Nano 20K version (iosys_picorv32 + FatFs on SPI): the SD card is read through the Companion's
// sd_card block (sources 0..5, 512 byte sectors) and the CPU reaches the Atari's memory through the
// core's DMA port, so there is no second SDRAM client.
//
// Clock: clk_core (28.6875 MHz). Memory map (byte addresses):
//   0x0000_0000 - 0x0000_3FFF  firmware BSRAM, 16 KB (code, data, stack)
//   0x0000_4000 and up         Atari memory through DMA (byte accesses, slow):
//        0x0020_0000 + a   Atari RAM / SDRAM at physical a      (a = 0 is $0000 of the 6502 map, PBI ROM at 0x3F2000 -> 0x1F2000)
//        0x0040_0000 + a   cartridge window, SDRAM 0x800000 + a (the core's emulated cartridge reads there)
//   0x0200_0050 time (ms) / 0x54 cycle counter / 0x60 core id
//   0x0200_0080 - 0x9F  sio_handler registers; 0xA0 virtual keys; 0xA8 cartridge mode; 0xAC/0xB0 SIO frame capture
//   0x0200_00B4 video options ([4] PBI present, read [8] PBI request); 0xC4 core control
//   0x0200_0100 - 0x13F Companion sector interface; 0x0200_0400 sector read buffer; 0x0200_0600 sector write buffer
//
// Adapted from iosys_picorv32.v (nand2mario, Tang Nano 20K port). GPL.
module rv_sys #(
    parameter FREQ = 28_687_500
)(
    input  wire        clk,
    input  wire        resetn,            // power-on reset (not the Atari core reset)
    input  wire        core_running,      // the Atari core is out of reset (DMA works only then)
    input  wire        cold_req_in,       // menu: Cold start (pulses)

    // core DMA port
    output reg         dma_fetch,
    output reg         dma_read,
    output reg  [25:0] dma_addr,
    output reg  [7:0]  dma_wdata,
    input  wire        dma_ready,
    input  wire [7:0]  dma_rdata,

    // sio_handler register interface
    output wire        sio_reg_sel,
    output wire [4:0]  sio_reg_addr,
    output wire [7:0]  sio_reg_wdata,
    output wire        sio_reg_wr,
    input  wire [15:0] sio_reg_rdata,
    output wire        sio_reg_en,
    input  wire [39:0] siocmd_bytes,
    input  wire [7:0]  siocmd_status,
    input  wire [7:0]  siocmd_seq,
    output wire        siocmd_ack,

    // configuration to the core
    output reg  [7:0]  cart_mode,
    output reg         pbi_en,
    input  wire        pbi_req,
    output reg  [31:0] dbg_reg,           // firmware debug word, drawn as boxes on the picture
    output reg         core_hold,         // firmware holds the Atari core in reset
    output reg  [7:0]  virt_mod,
    output reg  [7:0]  virt_key1,

    // Companion sd_card (sources 0-5: D1-D4, cartridge, XEX)
    output reg  [7:0]  sd_rstart,
    output reg  [7:0]  sd_wstart,
    output reg  [31:0] sd_sector,
    input  wire        sd_busy,
    input  wire        sd_done,
    input  wire        sd_outen,
    input  wire [8:0]  sd_outaddr,
    input  wire [7:0]  sd_outbyte,
    output wire [7:0]  sd_inbyte,
    input  wire [7:0]  image_mounted,
    input  wire [63:0] image_size
);

// ── CPU ───────────────────────────────────────────────────────────────────────────
wire        mem_valid;
reg         mem_ready;
wire [31:0] mem_addr, mem_wdata;
wire [3:0]  mem_wstrb;
reg  [31:0] mem_rdata;

picorv32 #(
    .CATCH_ILLINSN(0), .ENABLE_COUNTERS(0), .ENABLE_COUNTERS64(0),
    .CATCH_MISALIGN(0), .TWO_STAGE_SHIFT(0)
) rv32 (
    .clk(clk), .resetn(resetn),
    .mem_valid(mem_valid), .mem_ready(mem_ready), .mem_addr(mem_addr),
    .mem_wdata(mem_wdata), .mem_wstrb(mem_wstrb), .mem_rdata(mem_rdata)
);

wire wr = |mem_wstrb;

// ── address decode ─────────────────────────────────────────────────────────────────
wire lowregion  = mem_valid && mem_addr[31:23] == 9'd0;
wire bram_sel   = lowregion && (mem_addr[22:14] == 9'd0);     // < 16 KB
wire ram_sel    = lowregion && (mem_addr[22:14] != 9'd0);     // Atari memory via DMA
wire io_sel     = mem_valid && mem_addr[31:12] == 20'h02000;

wire a_time     = io_sel && mem_addr[11:0] == 12'h050;
wire a_cycle    = io_sel && mem_addr[11:0] == 12'h054;
wire a_id       = io_sel && mem_addr[11:0] == 12'h060;
wire a_vkbd0    = io_sel && mem_addr[11:0] == 12'h0a0;
wire a_cart     = io_sel && mem_addr[11:0] == 12'h0a8;
wire a_siocmd_a = io_sel && mem_addr[11:0] == 12'h0ac;
wire a_siocmd_b = io_sel && mem_addr[11:0] == 12'h0b0;
wire a_vopts    = io_sel && mem_addr[11:0] == 12'h0b4;
wire a_corectl  = io_sel && mem_addr[11:0] == 12'h0c4;
wire a_dbg      = io_sel && mem_addr[11:0] == 12'h0c8;
wire a_sd_cmd   = io_sel && mem_addr[11:0] == 12'h100;
wire a_sd_sect  = io_sel && mem_addr[11:0] == 12'h104;
wire a_sd_stat  = io_sel && mem_addr[11:0] == 12'h108;
wire a_sd_mnt   = io_sel && mem_addr[11:0] == 12'h10c;
wire a_sd_size  = io_sel && mem_addr[11:5] == 7'h09 && mem_addr[4:2] < 3'd6;   // 0x120 + 4*i
wire a_rbuf     = io_sel && mem_addr[11:9] == 3'b010;                          // 0x400-0x5FF
wire a_wbuf     = io_sel && mem_addr[11:9] == 3'b011;                          // 0x600-0x7FF

assign siocmd_ack = a_siocmd_b && wr;

// ── sio_handler window 0x0200_0080 - 0x9F (same decode as the Nano top) ──────────────
assign sio_reg_sel   = mem_valid && (mem_addr[31:5] == 27'h0100_004);
assign sio_reg_addr  = mem_addr[6:2];
assign sio_reg_wdata = mem_wdata[7:0];
assign sio_reg_en    = sio_reg_sel && !sio_ready;
assign sio_reg_wr    = wr && sio_reg_en;
reg sio_ready;
always @(posedge clk) begin
    if (!resetn) sio_ready <= 1'b0;
    else         sio_ready <= sio_reg_sel && !sio_ready;
end

// ── firmware BSRAM ───────────────────────────────────────────────────────────────────
wire [31:0] bram_rdata;
wire        bram_ready;
fw_bram #(.AWORDS(4096), .AW(12)) fw_bram_inst (
    .clk(clk), .sel(bram_sel), .waddr(mem_addr[13:2]),
    .wdata(mem_wdata), .wstrb(bram_sel ? mem_wstrb : 4'b0000),
    .rdata(bram_rdata), .ready(bram_ready)
);

// ── time / cycle counters ─────────────────────────────────────────────────────────────
reg [31:0] time_reg, cycle_reg;
reg [$clog2(FREQ/1000)-1:0] time_cnt;
always @(posedge clk) begin
    if (!resetn) begin
        time_reg <= 0; time_cnt <= 0; cycle_reg <= 0;
    end else begin
        cycle_reg <= cycle_reg + 1;
        time_cnt  <= time_cnt + 1;
        if (time_cnt == FREQ/1000-1) begin
            time_cnt <= 0;
            time_reg <= time_reg + 1;
        end
    end
end

// ── simple registers ────────────────────────────────────────────────────────────────────
reg [1:0] pbi_req_s;
reg       cold_req;
always @(posedge clk) begin
    if (!resetn) cold_req <= 1'b0;
    else if (cold_req_in) cold_req <= 1'b1;
    else if (a_corectl && mem_wstrb[0] && mem_wdata[1]) cold_req <= 1'b0;
end
always @(posedge clk) pbi_req_s <= {pbi_req_s[0], pbi_req};

always @(posedge clk) begin
    if (!resetn) begin
        cart_mode <= 8'h00; pbi_en <= 1'b0; core_hold <= 1'b1;
        virt_mod <= 8'h00; virt_key1 <= 8'h00; dbg_reg <= 32'd0;
    end else begin
        if (a_dbg && wr) begin
            if (mem_wstrb[0]) dbg_reg[7:0]   <= mem_wdata[7:0];
            if (mem_wstrb[1]) dbg_reg[15:8]  <= mem_wdata[15:8];
            if (mem_wstrb[2]) dbg_reg[23:16] <= mem_wdata[23:16];
            if (mem_wstrb[3]) dbg_reg[31:24] <= mem_wdata[31:24];
        end
        if (a_vkbd0 && wr) begin
            if (mem_wstrb[0]) virt_mod  <= mem_wdata[7:0];
            if (mem_wstrb[1]) virt_key1 <= mem_wdata[15:8];
        end
        if (a_cart && mem_wstrb[0])   cart_mode <= mem_wdata[7:0];
        if (a_vopts && mem_wstrb[0])  pbi_en    <= mem_wdata[4];
        if (a_corectl && mem_wstrb[0]) core_hold <= mem_wdata[0];
    end
end

// ── Companion sector interface ────────────────────────────────────────────────────────────
// 0x100 W: [2:0] source, [8] read, [9] write: starts a sector transfer (sector number in 0x104)
// 0x108 R: [0] busy (a transfer is pending), [1] done (cleared by a new command)
// 0x10C R: sticky image-changed flags [5:0], W: 1 bits clear them
// 0x120+4*i R: size of the image on source i (low 32 bits, 0 = ejected), captured when it was mounted
reg        sd_pending, sd_done_flag;
reg [5:0]  mnt_flags;
reg [31:0] img_size [0:5];
integer i;
always @(posedge clk) begin
    if (!resetn) begin
        sd_rstart <= 8'd0; sd_wstart <= 8'd0; sd_sector <= 32'd0;
        sd_pending <= 1'b0; sd_done_flag <= 1'b0; mnt_flags <= 6'd0;
        for (i = 0; i < 6; i = i + 1) img_size[i] <= 32'd0;
    end else begin
        for (i = 0; i < 6; i = i + 1)
            if (image_mounted[i]) begin
                img_size[i] <= image_size[31:0];
                mnt_flags[i] <= 1'b1;
            end
        if (a_sd_mnt && wr) mnt_flags <= mnt_flags & ~mem_wdata[5:0] | image_mounted[5:0];
        if (a_sd_sect && wr) sd_sector <= mem_wdata;
        if (a_sd_stat && wr) begin sd_pending <= 1'b0; sd_rstart <= 8'd0; sd_wstart <= 8'd0; end
        if (a_sd_cmd && wr && !sd_pending) begin
            sd_pending <= 1'b1; sd_done_flag <= 1'b0;
            sd_rstart <= mem_wdata[8] ? (8'd1 << mem_wdata[2:0]) : 8'd0;
            sd_wstart <= mem_wdata[9] ? (8'd1 << mem_wdata[2:0]) : 8'd0;
        end
        if (sd_pending && sd_done) begin
            sd_pending <= 1'b0; sd_done_flag <= 1'b1;
            sd_rstart <= 8'd0; sd_wstart <= 8'd0;
        end
    end
end

// read buffer: bytes arriving from the card (port A on the card side, port B for the CPU)
reg [7:0] rb0 [0:127];
reg [7:0] rb1 [0:127];
reg [7:0] rb2 [0:127];
reg [7:0] rb3 [0:127];
reg [31:0] rbuf_q;
always @(posedge clk) begin
    if (sd_outen) begin
        case (sd_outaddr[1:0])
        2'd0: rb0[sd_outaddr[8:2]] <= sd_outbyte;
        2'd1: rb1[sd_outaddr[8:2]] <= sd_outbyte;
        2'd2: rb2[sd_outaddr[8:2]] <= sd_outbyte;
        2'd3: rb3[sd_outaddr[8:2]] <= sd_outbyte;
        endcase
    end
    rbuf_q <= {rb3[mem_addr[8:2]], rb2[mem_addr[8:2]], rb1[mem_addr[8:2]], rb0[mem_addr[8:2]]};
end

// write buffer: filled by the CPU, read by the card side (1 cycle latency)
reg [7:0] wb0 [0:127];
reg [7:0] wb1 [0:127];
reg [7:0] wb2 [0:127];
reg [7:0] wb3 [0:127];
reg [31:0] wbuf_q;
reg [1:0]  wb_lane;
always @(posedge clk) begin
    if (a_wbuf && mem_wstrb[0]) wb0[mem_addr[8:2]] <= mem_wdata[7:0];
    if (a_wbuf && mem_wstrb[1]) wb1[mem_addr[8:2]] <= mem_wdata[15:8];
    if (a_wbuf && mem_wstrb[2]) wb2[mem_addr[8:2]] <= mem_wdata[23:16];
    if (a_wbuf && mem_wstrb[3]) wb3[mem_addr[8:2]] <= mem_wdata[31:24];
    wbuf_q  <= {wb3[sd_outaddr[8:2]], wb2[sd_outaddr[8:2]], wb1[sd_outaddr[8:2]], wb0[sd_outaddr[8:2]]};
    wb_lane <= sd_outaddr[1:0];
end
assign sd_inbyte = wbuf_q[wb_lane*8 +: 8];

// ── Atari memory through the core's DMA port ──────────────────────────────────────────────
// One byte at a time. A read of a word is four byte reads (the CPU bus carries no read size).
// After each completion the request is dropped and the bridge waits long enough for the
// core's DMA state machine to be idle again, so a late completion cannot be taken for the next one.
localparam [2:0] D_IDLE = 3'd0, D_REQ = 3'd1, D_DRAIN = 3'd2, D_DONE = 3'd3;
reg [2:0]  d_state;
reg [1:0]  d_lane;
reg [31:0] d_rdata;
reg        d_ready;
reg [6:0]  d_wait;
reg [25:0] d_base;
// the core's address decoder: < 0x40000 is the Atari CPU view, raw SDRAM needs bit 25 set
wire [23:0] d_p    = mem_addr[22] ? (24'h800000 | {2'b0, mem_addr[21:0]}) : {3'b0, mem_addr[20:0]};
wire [25:0] d_phys = (d_p < 24'h040000) ? {2'b0, d_p} : (26'h2000000 | {2'b0, d_p});

always @(posedge clk) begin
    d_ready <= 1'b0;
    if (!resetn) begin
        d_state <= D_IDLE; dma_fetch <= 1'b0; dma_read <= 1'b1; d_lane <= 2'd0;
        d_rdata <= 32'd0; dma_addr <= 26'd0; dma_wdata <= 8'd0; d_wait <= 7'd0;
    end else begin
        case (d_state)
        D_IDLE: begin
            dma_fetch <= 1'b0;
            if (ram_sel && !d_ready) begin
                if (!core_running) begin             // no core, no DMA: answer at once (reads 0)
                    d_rdata <= 32'd0;
                    d_ready <= 1'b1;
                    d_state <= D_DONE;
                end else begin
                    d_lane <= 2'd0;
                    d_base <= d_phys & ~26'd3;
                    d_rdata <= 32'd0;
                    d_state <= D_REQ;
                end
            end
        end

        D_REQ: begin
            if (!core_running) begin
                d_ready <= 1'b1; d_state <= D_DONE; dma_fetch <= 1'b0;
            end else if (!dma_fetch) begin
                // skip lanes that are not written
                if (wr && !mem_wstrb[d_lane]) begin
                    if (d_lane == 2'd3) begin d_ready <= 1'b1; d_state <= D_DONE; end
                    else d_lane <= d_lane + 2'd1;
                end else begin
                    dma_addr  <= d_base + {24'd0, d_lane};
                    dma_read  <= !wr;
                    dma_wdata <= mem_wdata[d_lane*8 +: 8];
                    dma_fetch <= 1'b1;
                end
            end else if (dma_ready) begin
                dma_fetch <= 1'b0;
                if (!wr) d_rdata[d_lane*8 +: 8] <= dma_rdata;
                d_wait <= 7'd0;
                d_state <= D_DRAIN;
            end
        end

        D_DRAIN: begin
            d_wait <= d_wait + 7'd1;
            if (d_wait == 7'd47) begin
                if (d_lane == 2'd3) begin d_ready <= 1'b1; d_state <= D_DONE; end
                else begin d_lane <= d_lane + 2'd1; d_state <= D_REQ; end
            end
        end

        D_DONE: if (!ram_sel) d_state <= D_IDLE;
        endcase
    end
end

// ── bus ready / read data ─────────────────────────────────────────────────────────────────
wire reg_sel = a_time || a_cycle || a_id || a_vkbd0 || a_cart || a_siocmd_a || a_siocmd_b ||
               a_vopts || a_corectl || a_dbg || a_sd_cmd || a_sd_sect || a_sd_stat || a_sd_mnt || a_sd_size ||
               a_wbuf;
reg rbuf_ready;
always @(posedge clk) rbuf_ready <= a_rbuf && !rbuf_ready;

always @* begin
    mem_ready = bram_ready || d_ready || reg_sel || sio_ready || rbuf_ready;
    mem_rdata = 32'd0;
    if (bram_ready)        mem_rdata = bram_rdata;
    else if (d_ready)      mem_rdata = d_rdata;
    else if (rbuf_ready)   mem_rdata = rbuf_q;
    else if (sio_reg_sel)  mem_rdata = {16'd0, sio_reg_rdata};
    else if (a_time)       mem_rdata = time_reg;
    else if (a_cycle)      mem_rdata = cycle_reg;
    else if (a_id)         mem_rdata = 32'd800;
    else if (a_vkbd0)      mem_rdata = {16'd0, virt_key1, virt_mod};
    else if (a_cart)       mem_rdata = {24'd0, cart_mode};
    else if (a_siocmd_a)   mem_rdata = siocmd_bytes[31:0];
    else if (a_siocmd_b)   mem_rdata = {8'd0, siocmd_seq, siocmd_status, siocmd_bytes[39:32]};
    else if (a_vopts)      mem_rdata = {23'd0, pbi_req_s[1], 3'd0, pbi_en, 4'd0};
    else if (a_corectl)    mem_rdata = {29'd0, cold_req, core_running, core_hold};
    else if (a_sd_stat)    mem_rdata = {30'd0, sd_done_flag, sd_pending};
    else if (a_sd_mnt)     mem_rdata = {26'd0, mnt_flags};
    else if (a_sd_size)    mem_rdata = img_size[mem_addr[4:2]];
end

endmodule
