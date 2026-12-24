/*
    atari_sysctrl.v

    System control interface from/via the FPGA Companion MCU, for the Atari 8-bit core on the
    Papilio Retrocade.

    Derived from sega8_sysctrl.v of Papilio-Retrocade/PCENano, which derives from MiSTle-Dev/snescore
    src/mistle/sysctrl.v (Till Harbaum). Changed: the config values of the Atari menu
    (see atari800.xml), a 2 KiB menu ROM (atari800_xml.hex).
*/

module atari_sysctrl (
  input		    clk,
  input		    reset,

  input		    data_in_strobe,
  input		    data_in_start,
  input [7:0]	    data_in,
  output reg [7:0]  data_out,

  // interrupt interface
  output	    int_out_n,
  input [7:0]	    int_in,
  output reg [7:0]  int_ack,

  // values controlled by the OSD (see atari800.xml)
  output	    system_reset,        // "R"  bit 0 warm reset, bit 1 cold (keep core in reset)
  output	    system_cold,         // "R"  bit 1
  output	    system_buttons_order,// fixed 0: Companion's Xbox pad mapping
  output reg [2:0]  cfg_ram,             // "M"  RAM_SELECT of the core (0..6)
  output reg [1:0]  cfg_scanline,        // "C"  0/25/50/100 %
  output reg	    cfg_basic_off,       // "B"  1 = hold OPTION at boot (BASIC off)
  output reg	    cfg_stereo,          // "S"  dual POKEY
  output reg	    cfg_pal,             // "P"  0 NTSC, 1 PAL
  output reg	    cfg_joy_swap         // "J"  swap the two pads
);

assign system_buttons_order = 1'b0;

reg [3:0] state;
reg [7:0] command;
reg [7:0] id;

reg coldboot = 1'b1;
reg sys_int = 1'b1;

assign int_out_n = (int_in != 8'h00 || sys_int)?1'b0:1'b1;

reg [1:0] main_reset;
assign system_reset = main_reset[0];
assign system_cold  = main_reset[1];

// menu ROM, the gzipped atari800.xml:  gzip -n -9 atari800.xml; xxd -c1 -p atari800.xml.gz > atari800_xml.hex
reg [10:0] menu_rom_addr;
reg [7:0] menu_rom_data;
reg [7:0] atari_xml[2048];
initial $readmemh("atari800_xml.hex", atari_xml);

always @(posedge clk)
     menu_rom_data <= atari_xml[menu_rom_addr];

always @(posedge clk) begin
   if(reset) begin
      state <= 4'd0;
      main_reset <= 2'b11;
      cfg_ram <= 3'd1;        // 128 KB
      cfg_scanline <= 2'd0;
      cfg_basic_off <= 1'b0;
      cfg_stereo <= 1'b0;
      cfg_pal <= 1'b0;
      cfg_joy_swap <= 1'b0;
      int_ack <= 8'h00;
      coldboot <= 1'b1;
      sys_int <= 1'b1;       // coldboot interrupt
   end
   else
   begin
      int_ack <= 8'h00;

      if(int_ack[0]) sys_int <= 1'b0;

      if(data_in_strobe) begin
        if(data_in_start) begin
            state <= 4'd0;
            command <= data_in;
	    menu_rom_addr <= 11'h000;
            data_out <= 8'h00;
        end else begin
            if(state != 4'd15) state <= state + 4'd1;

            // CMD 0: status data
            if(command == 8'd0) begin
                if(state == 4'd0) data_out <= 8'h5c;   // \ magic marker to identify a valid
                if(state == 4'd1) data_out <= 8'h42;   // / FPGA core
                if(state == 4'd2) data_out <= 8'h00;   // core id 0 = Generic core (menu from the core)
            end

            // CMD 3: return button state (no buttons on the Retrocade)
            if(command == 8'd3)
               data_out <= 8'h00;

            // CMD 4: config values (e.g. set by user via OSD)
            if(command == 8'd4) begin
               if(state == 4'd0) id <= data_in;

                if(state == 4'd1) begin
                   if(id == "R") main_reset <= data_in[1:0];
                   if(id == "M") cfg_ram <= data_in[2:0];
                   if(id == "C") cfg_scanline <= data_in[1:0];
                   if(id == "B") cfg_basic_off <= data_in[0];
                   if(id == "S") cfg_stereo <= data_in[0];
                   if(id == "P") cfg_pal <= data_in[0];
                   if(id == "J") cfg_joy_swap <= data_in[0];
                end
            end

            // CMD 5: interrupt control
            if(command == 8'd5) begin
                if(state == 4'd0) int_ack <= data_in;
                data_out <= { int_in[7:1], sys_int };
            end

            // CMD 6: read system interrupt source
            if(command == 8'd6) begin
                data_out <= { 7'b0000000, coldboot };
                if(state == 4'd0) coldboot <= 1'b0;
            end

            // CMD 8: read (menu) config
            if(command == 8'd8) begin
	       data_out <= menu_rom_data;
	       menu_rom_addr <= menu_rom_addr + 11'd1;
	    end
         end
      end
   end
end

endmodule
