// atari_rom_loader.sv - receives the OS and BASIC ROM images that the Companion uploads (image
// elements 0 and 1 of the menu, sd_card ROM image FIFO) and writes them into the SDRAM where the
// Atari core expects them (XL/XE mode, low_memory = 0):
//     image 0  OS ROM     16 KB at 0x1F4000
//     image 1  BASIC ROM   8 KB at 0x1F0000
// The core is held in reset while an upload runs (output `loading`), so the loader owns the SDRAM
// controller: it speaks Mark Watson's sdram_statemachine protocol (REQUEST is a toggle pulse, COMPLETE
// returns high when the byte is written). Images of any other size are refused.
//
// Written for the Papilio Retrocade port of Atari800Nano. Upload handshake pattern: NanoMig top.sv.
module atari_rom_loader (
    input  wire        clk,
    input  wire        resetn,

    // sd_card ROM image interface
    input  wire        sel_strobe,
    input  wire [2:0]  sel_index,
    input  wire [63:0] image_size,
    output wire        accepted,          // combinational, valid in the clock of sel_strobe
    input  wire        data_available,
    input  wire [7:0]  data,
    output reg         data_strobe,

    // SDRAM statemachine (8 bit writes)
    output reg         ram_req,
    output reg  [24:0] ram_addr,
    output reg  [31:0] ram_data,
    input  wire        ram_complete,

    output reg         loading,
    output reg         os_override,
    output reg         basic_override
);

localparam [24:0] OS_ADDR    = 25'h1F4000;
localparam [24:0] BASIC_ADDR = 25'h1F0000;

wire is_os    = (sel_index == 3'd0) && (image_size == 64'd16384);
wire is_basic = (sel_index == 3'd1) && (image_size == 64'd8192);
assign accepted = sel_strobe && (is_os || is_basic);

localparam [2:0] S_IDLE = 3'd0, S_SETTLE = 3'd1, S_FETCH = 3'd2, S_PUT = 3'd3, S_WAIT = 3'd4, S_DONE = 3'd5;

reg [2:0]  state;
reg [14:0] remaining;
reg [24:0] wr_ptr;
reg        cur_os;
reg [4:0]  settle;

always @(posedge clk) begin
    ram_req <= 1'b0;
    data_strobe <= 1'b0;

    if (!resetn) begin
        state <= S_IDLE;
        loading <= 1'b0;
        os_override <= 1'b0;
        basic_override <= 1'b0;
        remaining <= 15'd0;
        wr_ptr <= 25'd0;
        ram_addr <= 25'd0;
        ram_data <= 32'd0;
        cur_os <= 1'b0;
        settle <= 5'd0;
    end else begin
        case (state)
        S_IDLE: begin
            if (sel_strobe && (is_os || is_basic)) begin
                cur_os    <= is_os;
                wr_ptr    <= is_os ? OS_ADDR : BASIC_ADDR;
                remaining <= is_os ? 15'd16384 : 15'd8192;
                loading   <= 1'b1;          // puts the core in reset, the SDRAM becomes ours
                settle    <= 5'd0;
                state     <= S_SETTLE;
            end
        end

        S_SETTLE: begin
            settle <= settle + 5'd1;
            if (&settle) state <= S_FETCH;
        end

        S_FETCH: if (data_available) begin
            ram_req  <= 1'b1;
            ram_addr <= wr_ptr;
            ram_data <= {24'd0, data};
            data_strobe <= 1'b1;            // pops the FIFO, the next byte shows up while we write
            state    <= S_WAIT;
        end

        // the pulse is registered above; COMPLETE is low in the clock of the pulse and the next one
        S_WAIT: if (!ram_req && ram_complete) begin
            wr_ptr    <= wr_ptr + 25'd1;
            remaining <= remaining - 15'd1;
            state     <= (remaining == 15'd1) ? S_DONE : S_FETCH;
        end

        S_DONE: begin
            if (cur_os) os_override <= 1'b1; else basic_override <= 1'b1;
            loading <= 1'b0;
            state   <= S_IDLE;
        end

        default: state <= S_IDLE;
        endcase
    end
end

endmodule
