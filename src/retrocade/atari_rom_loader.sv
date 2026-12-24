// atari_rom_loader.sv - copies the OS and BASIC ROM override files (Companion sd_card sources 6 and 7)
// into the SDRAM at the addresses the Atari core expects (XL/XE mode, low_memory = 0):
//     OS ROM    16 KB at 0x1F4000     (source 6)
//     BASIC ROM  8 KB at 0x1F0000     (source 7)
// The core is held in reset while a copy runs (output `loading`), so the loader owns the SDRAM
// controller: it speaks Mark Watson's sdram_statemachine protocol (REQUEST is a toggle pulse, COMPLETE
// returns high when the byte is written).
//
// Written for the Papilio Retrocade port of Atari800Nano. Pattern: sega8_loader.v (PCENano).
module atari_rom_loader (
    input  wire        clk,
    input  wire        resetn,

    // Companion sd_card
    input  wire [7:0]  image_mounted,
    input  wire [63:0] image_size,
    output reg  [7:0]  sd_rd,          // one-hot source
    output reg  [31:0] sd_sector,
    input  wire        sd_busy,
    input  wire        sd_done,
    input  wire        sd_outen,
    input  wire [8:0]  sd_outaddr,
    input  wire [7:0]  sd_outdata,

    // SDRAM statemachine (8 bit writes)
    output reg         ram_req,
    output reg  [24:0] ram_addr,
    output reg  [31:0] ram_data,
    input  wire        ram_complete,

    output reg         loading,
    output reg         os_override,    // an OS ROM override has been copied
    output reg         basic_override  // a BASIC ROM override has been copied
);

localparam [24:0] OS_ADDR    = 25'h1F4000;
localparam [24:0] BASIC_ADDR = 25'h1F0000;

localparam [3:0] S_IDLE = 4'd0, S_READ = 4'd1, S_FETCH = 4'd2, S_PUT = 4'd3, S_WAIT = 4'd4,
                 S_NEXT = 4'd5, S_DONE = 4'd6;

reg [3:0]  state;
reg [7:0]  mounted_d;
reg [7:0]  pend;                // sources whose mount edge was seen
reg [2:0]  src;
reg [14:0] remaining;           // bytes still to write
reg [24:0] wr_ptr;
reg [8:0]  idx;

reg [7:0] sbuf [0:511];
reg [7:0] sbuf_q;
always @(posedge clk) begin
    if (sd_outen) sbuf[sd_outaddr] <= sd_outdata;
    sbuf_q <= sbuf[idx];
end

wire [63:0] size = image_size;

always @(posedge clk) begin
    ram_req <= 1'b0;
    mounted_d <= image_mounted;

    if (!resetn) begin
        state <= S_IDLE;
        sd_rd <= 8'd0;
        sd_sector <= 32'd0;
        loading <= 1'b0;
        os_override <= 1'b0;
        basic_override <= 1'b0;
        pend <= 8'd0;
        mounted_d <= 8'd0;
        remaining <= 15'd0;
        wr_ptr <= 25'd0;
        idx <= 9'd0;
        src <= 3'd6;
        ram_addr <= 25'd0;
        ram_data <= 32'd0;
    end else begin
        if (image_mounted[6] && !mounted_d[6]) pend[6] <= 1'b1;
        if (image_mounted[7] && !mounted_d[7]) pend[7] <= 1'b1;
        if (sd_busy) sd_rd <= 8'd0;

        case (state)
        S_IDLE: begin
            if (pend[6]) begin
                pend[6] <= 1'b0;
                // an eject is a mount with size 0; wrong sizes are refused (keep what is loaded)
                if (size == 64'd16384) begin
                    src <= 3'd6; loading <= 1'b1; remaining <= 15'd16384; wr_ptr <= OS_ADDR;
                    sd_sector <= 32'd0; sd_rd <= 8'h40; state <= S_READ;
                end
            end else if (pend[7]) begin
                pend[7] <= 1'b0;
                if (size == 64'd8192) begin
                    src <= 3'd7; loading <= 1'b1; remaining <= 15'd8192; wr_ptr <= BASIC_ADDR;
                    sd_sector <= 32'd0; sd_rd <= 8'h80; state <= S_READ;
                end
            end else begin
                loading <= 1'b0;
            end
        end

        S_READ: if (sd_done) begin idx <= 9'd0; state <= S_FETCH; end

        S_FETCH: state <= S_PUT;

        S_PUT: begin
            ram_req  <= 1'b1;
            ram_addr <= wr_ptr;
            ram_data <= {24'd0, sbuf_q};
            state    <= S_WAIT;
        end

        // the pulse is registered above; COMPLETE is low in the clock of the pulse and the next one
        S_WAIT: if (!ram_req && ram_complete) begin
            wr_ptr    <= wr_ptr + 25'd1;
            remaining <= remaining - 15'd1;
            idx       <= idx + 9'd1;
            if (remaining == 15'd1) state <= S_DONE;
            else if (idx == 9'd511) state <= S_NEXT;
            else                    state <= S_FETCH;
        end

        S_NEXT: begin
            sd_sector <= sd_sector + 32'd1;
            sd_rd     <= (src == 3'd6) ? 8'h40 : 8'h80;
            state     <= S_READ;
        end

        S_DONE: begin
            if (src == 3'd6) os_override <= 1'b1; else basic_override <= 1'b1;
            state   <= S_IDLE;
        end

        default: state <= S_IDLE;
        endcase
    end
end

endmodule
