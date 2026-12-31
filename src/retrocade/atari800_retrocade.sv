// Atari 800XL / 5200 core on the Papilio Retrocade (Tang Primer 20K module, GW2A-LV18PG256C8/I7,
// ESP32-S3 FPGA-Companion, W9825G6KH 16 bit SDRAM, microSD through the Companion).
//
// Derived from src/tang_top.sv (Atari800Nano, Carlos Bravo's Tang Nano 20K port of Mark Watson's
// atari800core, see LICENSE). What changed against the Nano 20K top:
//   * Retrocade pins only: no buttons, LEDs, UART, USB host, DB9 joysticks, onboard flash.
//   * SDRAM: Mark Watson's 16 bit sdram_statemachine (the one of Atari800_MiSTer) on the external
//     W9825G6KH, wired straight to the core (13 bit rows, 9 bit columns, no CKE pin).
//   * Companion (ESP32-S3) replaces PicoRV32 + OSD + FatFs/SPI: menu, SD card images, HID, pads.
//   * The OS and BASIC ROM come from the SD card through Companion sources 6 and 7
//     (atari_rom_loader). Disk drive, cartridges and XEX loading are added in later stages.
//   * HDMI: same genlocked scandoubler as the Nano; differential outputs are ELVDS on the 3.3 V bank.
module atari800_retrocade (
    input  wire        sys_clk,         // 27 MHz crystal

    // microSD socket (SD mode, 4 bit); the ESP32 reads it through the FPGA
    output wire        sdclk,
    inout  wire        sdcmd,
    inout  wire [3:0]  sddat,

    // FPGA Companion on the ESP32-S3
    input  wire        mcu_clk,
    input  wire        mcu_ss,
    output wire        mcu_dout,
    input  wire        mcu_din,
    output wire        mcu_intn,

    // external 16 bit SDRAM (W9825G6KH). CKE is not wired on this board.
    output wire        O_sdram_clk,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_wen_n,
    inout  wire [15:0] IO_sdram_dq,
    output wire [12:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    output wire [1:0]  O_sdram_dqm,

    // HDMI
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n
);

// ── Clocks (as the Nano 20K top): 27 -> 114.75 MHz; core 28.6875 (÷4), SDRAM 57.375 (÷2),
// HDMI serial 286.875 (114.75 x 5/2), pixel 57.375 (÷5).
wire clk_5x, clk_pix, clk_108m, clk_usb_unused, clk_core, clk_mem;
wire pll_locked, pll_core_locked;

rpll_287m pll (.clk_in(clk_108m), .clk_287m(clk_5x), .locked(pll_locked));
rpll_108m pll_core_inst (.clk_in(sys_clk), .clk_108m(clk_108m), .clk_12m(clk_usb_unused), .locked(pll_core_locked));

// both dividers must leave reset on the same clk_108m edge (see tang_top.sv: phase of clk_core/clk_mem)
reg [1:0] clkdiv_rstn_sync = 2'b00;
always @(posedge clk_108m or negedge pll_core_locked) begin
    if (!pll_core_locked) clkdiv_rstn_sync <= 2'b00;
    else                  clkdiv_rstn_sync <= {clkdiv_rstn_sync[0], 1'b1};
end
wire clkdiv_rstn = clkdiv_rstn_sync[1];

CLKDIV #(.DIV_MODE("4"), .GSREN("false")) clkdiv_core (.CLKOUT(clk_core), .HCLKIN(clk_108m), .RESETN(clkdiv_rstn), .CALIB(1'b1));
CLKDIV #(.DIV_MODE("2"), .GSREN("false")) clkdiv_mem  (.CLKOUT(clk_mem),  .HCLKIN(clk_108m), .RESETN(clkdiv_rstn), .CALIB(1'b1));

// power-on reset: 1.2 ms after the PLL has locked
reg [15:0] rst_timer = 16'd0;
always @(posedge sys_clk) begin
    if (!pll_core_locked)        rst_timer <= 16'd0;
    else if (!rst_timer[15])     rst_timer <= rst_timer + 16'd1;
end
wire hw_reset_n = rst_timer[15] && pll_core_locked;
wire hdmi_rst_n = hw_reset_n && pll_locked;

CLKDIV #(.DIV_MODE("5"), .GSREN("false")) clkdiv_hdmi (.CLKOUT(clk_pix), .HCLKIN(clk_5x), .RESETN(hdmi_rst_n), .CALIB(1'b1));

// the SDRAM chip clock is the controller clock, 180 degrees out of phase
assign O_sdram_clk = ~clk_mem;

// ── Companion (clk_core domain) ──────────────────────────────────────────────
wire       mcu_sys_strobe, mcu_hid_strobe, mcu_osd_strobe, mcu_sdc_strobe, mcu_start;
wire [7:0] mcu_data_out, sys_data_out, hid_data_out, sdc_data_out;
wire [7:0] osd_data_out = 8'h55;     // the OSD has no read data

wire core_resetn_pre = hw_reset_n;   // Companion blocks run whenever the clocks do

mcu_spi mcu (
    .clk(clk_core), .reset(!core_resetn_pre),
    .spi_io_ss(mcu_ss), .spi_io_clk(mcu_clk), .spi_io_din(mcu_din), .spi_io_dout(mcu_dout),
    .mcu_sys_strobe(mcu_sys_strobe), .mcu_hid_strobe(mcu_hid_strobe),
    .mcu_osd_strobe(mcu_osd_strobe), .mcu_sdc_strobe(mcu_sdc_strobe),
    .mcu_start(mcu_start),
    .mcu_sys_din(sys_data_out), .mcu_hid_din(hid_data_out),
    .mcu_osd_din(osd_data_out), .mcu_sdc_din(sdc_data_out),
    .mcu_dout(mcu_data_out)
);

wire [7:0] int_ack;
wire       sdc_int, hid_int;

wire [7:0] usb_kbd;
wire       kbd_strobe;
wire [7:0] joystick0, joystick1;

hid hid_inst (
    .clk(clk_core), .reset(!core_resetn_pre),
    .data_in_strobe(mcu_hid_strobe), .data_in_start(mcu_start), .data_in(mcu_data_out),
    .data_out(hid_data_out),
    .db9_port(6'b000000), .irq(hid_int), .iack(int_ack[1]),
    .usb_kbd(usb_kbd), .kbd_strobe(kbd_strobe),
    .joystick0(joystick0), .joystick1(joystick1),
    .numpad(), .mouse_btns(), .mouse_x(), .mouse_y(), .mouse_strobe(),
    .joystick0ax(), .joystick0ay(), .joystick1ax(), .joystick1ay(), .joystick_strobe(),
    .extra_button0(), .extra_button1()
);

wire        sys_reset, sys_cold;
wire        sys_buttons_order;
wire [2:0]  cfg_ram;
wire [1:0]  cfg_scanline;
wire        cfg_basic_off, cfg_stereo, cfg_pal, cfg_joy_swap;

atari_sysctrl sysctrl (
    .clk(clk_core), .reset(!core_resetn_pre),
    .data_in_strobe(mcu_sys_strobe), .data_in_start(mcu_start), .data_in(mcu_data_out),
    .data_out(sys_data_out),
    .int_out_n(mcu_intn), .int_in({4'b0000, sdc_int, 1'b0, hid_int, 1'b0}), .int_ack(int_ack),
    .system_reset(sys_reset), .system_cold(sys_cold), .system_buttons_order(sys_buttons_order),
    .cfg_ram(cfg_ram), .cfg_scanline(cfg_scanline), .cfg_basic_off(cfg_basic_off),
    .cfg_stereo(cfg_stereo), .cfg_pal(cfg_pal), .cfg_joy_swap(cfg_joy_swap)
);

// SD card (sources 0-3 D1-D4, 4 cartridge, 5 XEX, 6 OS ROM, 7 BASIC ROM)
wire [7:0]  sd_img_mounted;
wire [63:0] sd_img_size;
wire [7:0]  sd_rd, sd_wr;
wire [31:0] sd_lba;
wire [7:0]  sd_inbyte;
wire [2:0]  sd_rsrc;
wire        sd_busy, sd_done, sd_outen;
wire [8:0]  sd_outaddr;
wire [7:0]  sd_outbyte;

// disk/cart/XEX sector reads are added in a later stage; the ROM images arrive through the upload FIFO

wire        rom_sel_strobe, rom_accepted, rom_data_avail, rom_data_strobe;
wire [2:0]  rom_selected;
wire [7:0]  rom_data;

sd_card #(.CLK_DIV(3'd1), .IMAGE_FIFO_BITS(9)) sd_card_inst (
    .rstn(core_resetn_pre), .clk(clk_core),
    .sdclk(sdclk), .sdcmd(sdcmd), .sddat(sddat),
    .data_strobe(mcu_sdc_strobe), .data_start(mcu_start), .data_in(mcu_data_out), .data_out(sdc_data_out),
    .irq(sdc_int), .iack(int_ack[3]),
    .image_size(sd_img_size), .image_mounted(sd_img_mounted),
    .rom_image_selection_strobe(rom_sel_strobe), .rom_image_selected(rom_selected),
    .rom_image_accepted(rom_accepted), .rom_image_data_available(rom_data_avail),
    .rom_image_data(rom_data), .rom_image_data_strobe(rom_data_strobe),
    .rstart(sd_rd), .wstart(sd_wr), .rsector(sd_lba), .rsrc(sd_rsrc), .rbusy(sd_busy), .rdone(sd_done),
    .inbyte(sd_inbyte), .outen(sd_outen), .outaddr(sd_outaddr), .outbyte(sd_outbyte)
);

// ── SDRAM: Mark Watson's 16 bit controller, the core's bus straight onto it ──────────────────
wire        core_sdram_req, core_sdram_req_complete, core_sdram_read_en, core_sdram_write_en;
wire [24:0] core_sdram_addr;
wire [31:0] core_sdram_do, core_sdram_di;
wire        core_sdram_32, core_sdram_16, core_sdram_8, core_sdram_refresh;
wire        sdram_client_n;           // high once the SDRAM has been initialised
wire        sdram_complete;
wire [31:0] sdram_data_out;

wire        rom_loading;
wire        ld_req, ld_complete_unused;
wire [24:0] ld_ram_addr;
wire [31:0] ld_ram_data;
wire        os_override, basic_override;

// The loader owns the controller while the core is held in reset
reg  core_rst_s1 = 1'b0, core_rst_s2 = 1'b0;
wire core_reset_n = core_rst_s2;
wire use_loader = !core_reset_n;

wire        m_req   = use_loader ? ld_req                : core_sdram_req;
wire        m_rd    = use_loader ? 1'b0                  : core_sdram_read_en;
wire        m_wr    = use_loader ? 1'b1                  : core_sdram_write_en;
wire        m_8     = use_loader ? 1'b1                  : core_sdram_8;
wire        m_16    = use_loader ? 1'b0                  : core_sdram_16;
wire        m_32    = use_loader ? 1'b0                  : core_sdram_32;
wire [24:0] m_addr  = use_loader ? ld_ram_addr           : core_sdram_addr;
wire [31:0] m_di    = use_loader ? ld_ram_data           : core_sdram_di;

sdram_statemachine #(.ADDRESS_WIDTH(24), .AP_BIT(10), .COLUMN_WIDTH(9), .ROW_WIDTH(13)) sdram_adaptor (
    .CLK_SYSTEM(clk_core), .CLK_SDRAM(clk_mem), .RESET_N(hw_reset_n),
    .DATA_IN(m_di), .ADDRESS_IN(m_addr),
    .READ_EN(m_rd), .WRITE_EN(m_wr), .REQUEST(m_req),
    .BYTE_ACCESS(m_8), .WORD_ACCESS(m_16), .LONGWORD_ACCESS(m_32),
    .REFRESH(use_loader ? 1'b0 : core_sdram_refresh),
    .COMPLETE(sdram_complete), .DATA_OUT(sdram_data_out),
    .SDRAM_ADDR(O_sdram_addr), .SDRAM_DQ(IO_sdram_dq),
    .SDRAM_BA0(O_sdram_ba[0]), .SDRAM_BA1(O_sdram_ba[1]),
    .SDRAM_CKE(),
    .SDRAM_CS_N(O_sdram_cs_n), .SDRAM_RAS_N(O_sdram_ras_n), .SDRAM_CAS_N(O_sdram_cas_n), .SDRAM_WE_N(O_sdram_wen_n),
    .SDRAM_ldqm(O_sdram_dqm[0]), .SDRAM_udqm(O_sdram_dqm[1]),
    .reset_client_n(sdram_client_n)
);
assign core_sdram_req_complete = sdram_complete;
assign core_sdram_do = sdram_data_out;

atari_rom_loader loader (
    .clk(clk_core), .resetn(hw_reset_n && sdram_client_n),
    .sel_strobe(rom_sel_strobe), .sel_index(rom_selected), .image_size(sd_img_size), .accepted(rom_accepted),
    .data_available(rom_data_avail), .data(rom_data), .data_strobe(rom_data_strobe),
    .ram_req(ld_req), .ram_addr(ld_ram_addr), .ram_data(ld_ram_data), .ram_complete(sdram_complete),
    .loading(rom_loading), .os_override(os_override), .basic_override(basic_override)
);

// ── Core reset: held while the clocks start, the SDRAM initialises, a ROM is copied or the menu resets ──
// (asserted asynchronously, released synchronously on clk_core)
wire rv_core_hold;
wire [31:0] rv_dbg;
wire core_reset_n_raw = hw_reset_n && sdram_client_n && !rom_loading && !sys_reset && !sys_cold && !rv_core_hold;
always @(posedge clk_core or negedge core_reset_n_raw) begin
    if (!core_reset_n_raw) begin
        core_rst_s1 <= 1'b0;
        core_rst_s2 <= 1'b0;
    end else begin
        core_rst_s1 <= 1'b1;
        core_rst_s2 <= core_rst_s1;
    end
end

// ── Keyboard and pads ────────────────────────────────────────────────────────────────────────
wire [7:0] key_mod, key1, key2, key3, key4;
hid_keys keys (
    .clk(clk_core), .resetn(core_resetn_pre),
    .usb_kbd(usb_kbd), .kbd_strobe(kbd_strobe),
    .key_mod(key_mod), .key1(key1), .key2(key2), .key3(key3), .key4(key4)
);

wire [5:0] keyboard_scan;
wire [1:0] keyboard_response;
wire       consol_start, consol_select, consol_option;

// OSD visible: the menu owns the keyboard and the pads (see the OSD section below)
wire osd_active_core;

usb_to_atari800 keyboard (
    .clk(clk_core), .reset_n(core_reset_n),
    .key_modifiers(osd_active_core ? 8'h00 : key_mod),
    .key1(osd_active_core ? 8'h00 : key1), .key2(osd_active_core ? 8'h00 : key2),
    .key3(osd_active_core ? 8'h00 : key3), .key4(osd_active_core ? 8'h00 : key4),
    .pc_layout(1'b0),
    .keyboard_scan(keyboard_scan), .keyboard_response(keyboard_response),
    .consol_start(consol_start), .consol_select(consol_select), .consol_option(consol_option)
);

// Companion pad bits: 0 right, 1 left, 2 down, 3 up, 4 fire (A), 5 B. Atari sticks are active low:
// bit 0 up, 1 down, 2 left, 3 right, 4 fire.
function [4:0] to_stick_n(input [7:0] j);
    to_stick_n = ~{j[4] | j[5], j[0], j[1], j[2], j[3]};
endfunction
wire [4:0] pad1_n = to_stick_n(cfg_joy_swap ? joystick1 : joystick0);
wire [4:0] pad2_n = to_stick_n(cfg_joy_swap ? joystick0 : joystick1);
wire [4:0] joy1_to_core = osd_active_core ? 5'b11111 : pad1_n;
wire [4:0] joy2_to_core = osd_active_core ? 5'b11111 : pad2_n;

// ── Drive controller: PicoRV32 + SIO disk handler ───────────────────────────────────────────
wire        sio_rx_data_in;        // the drive's transmit line, the Atari's receive line
wire        enable_179_early;
wire        pbi_req_core;
wire        dma_fetch, dma_read, dma_ready;
wire [25:0] dma_addr;
wire [7:0]  dma_wdata;
wire [31:0] dma_memory_data;
wire [7:0]  rv_cart_mode, rv_virt_mod, rv_virt_key1;
wire        rv_pbi_en;

wire        sio_reg_sel, sio_reg_wr, sio_reg_en;
wire [4:0]  sio_reg_addr;
wire [7:0]  sio_reg_wdata;
wire [15:0] sio_reg_rdata;
wire [39:0] siocmd_bytes;
wire [7:0]  siocmd_status, siocmd_seq;
wire        siocmd_ack;

sio_handler sio_inst (
    .CLK(clk_core),
    .ADDR(sio_reg_addr),
    .CPU_DATA_IN(sio_reg_wdata),
    .EN(sio_reg_en),
    .WR_EN(sio_reg_wr),
    .RESET_N(hw_reset_n),
    .POKEY_ENABLE(enable_179_early),
    .SIO_DATA_IN(sio_rx_data_in),
    .SIO_COMMAND(sio_command),
    .SIO_DATA_OUT(sio_txd),
    .SIO_CLK_OUT(sio_clk_out),
    .DATA_OUT(sio_reg_rdata),
    .SIO_CMD_BYTES(siocmd_bytes),
    .SIO_CMD_STATUS(siocmd_status),
    .SIO_CMD_SEQ(siocmd_seq),
    .SIO_CMD_ACK(siocmd_ack)
);

rv_sys #(.FREQ(28_687_500)) rv (
    .clk(clk_core), .resetn(hw_reset_n), .core_running(core_reset_n), .cold_req_in(sys_cold),
    .dma_fetch(dma_fetch), .dma_read(dma_read), .dma_addr(dma_addr), .dma_wdata(dma_wdata),
    .dma_ready(dma_ready), .dma_rdata(dma_memory_data[7:0]),
    .sio_reg_sel(sio_reg_sel), .sio_reg_addr(sio_reg_addr), .sio_reg_wdata(sio_reg_wdata),
    .sio_reg_wr(sio_reg_wr), .sio_reg_rdata(sio_reg_rdata), .sio_reg_en(sio_reg_en),
    .siocmd_bytes(siocmd_bytes), .siocmd_status(siocmd_status), .siocmd_seq(siocmd_seq), .siocmd_ack(siocmd_ack),
    .dbg_reg(rv_dbg), .cart_mode(rv_cart_mode), .pbi_en(rv_pbi_en), .pbi_req(pbi_req_core), .core_hold(rv_core_hold),
    .virt_mod(rv_virt_mod), .virt_key1(rv_virt_key1),
    .sd_rstart(sd_rd), .sd_wstart(sd_wr), .sd_sector(sd_lba),
    .sd_busy(sd_busy), .sd_done(sd_done), .sd_outen(sd_outen), .sd_outaddr(sd_outaddr),
    .sd_outbyte(sd_outbyte), .sd_inbyte(sd_inbyte),
    .image_mounted(sd_img_mounted), .image_size(sd_img_size)
);

// ── Atari core ─────────────────────────────────────────────────────────────────────────────
wire [2:0] ram_sel_core = cfg_ram;     // quasi static, same clock
wire        video_vs, video_hs, video_blank, video_pixce, video_sof;
wire [7:0]  video_r, video_g, video_b;
wire [15:0] audio_l_pcm, audio_r_pcm;
wire        sio_command, sio_txd, sio_clk_out, sio_motor;

atari800core_simple_sdram #(
    .cycle_length               (16),
    .video_bits                 (8),
    .palette                    (0),
    .internal_rom               (0),
    .internal_ram               (0),
    .low_memory                 (0),
    .covox                      (1)
) core (
    .CLK                        (clk_core),
    .RESET_N                    (core_reset_n),

    .VIDEO_VS                   (video_vs),
    .VIDEO_HS                   (video_hs),
    .VIDEO_B                    (video_b),
    .VIDEO_G                    (video_g),
    .VIDEO_R                    (video_r),
    .VIDEO_BLANK                (video_blank),
    .VIDEO_PIXCE                (video_pixce),
    .VIDEO_BURST                (),
    .VIDEO_START_OF_FIELD       (video_sof),
    .VIDEO_ODD_LINE             (),
    .interlace_field            (),
    .interlace                  (),
    .interlace_enable           (1'b0),
    .HBLANK                     (),
    .VBLANK                     (),

    .STEREO                     (cfg_stereo),
    .AUDIO_L                    (audio_l_pcm),
    .AUDIO_R                    (audio_r_pcm),

    .JOY1_n                     (joy1_to_core),
    .JOY2_n                     (joy2_to_core),
    .JOY3_n                     (5'b11111),
    .JOY4_n                     (5'b11111),

    .KEYBOARD_RESPONSE          (keyboard_response),
    .KEYBOARD_SCAN              (keyboard_scan),

    .SIO_COMMAND                (sio_command),
    .SIO_RXD                    (sio_rx_data_in),
    .SIO_TXD                    (sio_txd),
    .SIO_CLOCK                  (sio_clk_out),
    .SIO_CLOCK_IN               (1'b1),
    .SIO_PROC                   (1'b1),
    .SIO_IRQ                    (1'b1),
    .SIO_MOTOR                  (sio_motor),
    .TAPE_AUDIO                 (8'h00),
    .ENABLE_179_EARLY           (enable_179_early),
    .PORTA_OUT_EXP              (),

    .CONSOL_START               (consol_start),
    .CONSOL_SELECT              (consol_select),
    .CONSOL_OPTION              (consol_option | cfg_basic_off | (rv_virt_key1 == 8'h41)),

    .SDRAM_REQUEST              (core_sdram_req),
    .SDRAM_REQUEST_COMPLETE     (core_sdram_req_complete),
    .SDRAM_READ_ENABLE          (core_sdram_read_en),
    .SDRAM_WRITE_ENABLE         (core_sdram_write_en),
    .SDRAM_ADDR                 (core_sdram_addr),
    .SDRAM_DO                   (core_sdram_do),
    .SDRAM_DI                   (core_sdram_di),
    .SDRAM_32BIT_WRITE_ENABLE   (core_sdram_32),
    .SDRAM_16BIT_WRITE_ENABLE   (core_sdram_16),
    .SDRAM_8BIT_WRITE_ENABLE    (core_sdram_8),
    .SDRAM_REFRESH              (core_sdram_refresh),

    .DMA_FETCH                  (dma_fetch),
    .DMA_READ_ENABLE            (dma_read),
    .DMA_32BIT_WRITE_ENABLE     (1'b0),
    .DMA_16BIT_WRITE_ENABLE     (1'b0),
    .DMA_8BIT_WRITE_ENABLE      (1'b1),
    .DMA_ADDR                   (dma_addr),
    .DMA_WRITE_DATA             ({24'd0, dma_wdata}),
    .MEMORY_READY_DMA           (dma_ready),
    .DMA_MEMORY_DATA            (dma_memory_data),

    .RAM_SELECT                 (ram_sel_core),
    .PAL                        (1'b0),
    .CLIP_SIDES                 (1'b0),
    .RESET_RNMI                 (1'b0),
    .ATARI800MODE               (1'b0),
    .PBI_ROM_MODE               (rv_pbi_en),
    .PBI_DISK_REQ               (pbi_req_core),
    .XEX_LOADER_MODE            (1'b0),
    .RTC                        (65'd0),
    .VBXE_SWITCH                (1'b0),
    .VBXE_REG_BASE              (1'b0),
    .VBXE_NTSC_FIX              (1'b0),
    .VBXE_PALETTE_RGB           (3'd0),
    .VBXE_PALETTE_INDEX         (8'd0),
    .VBXE_PALETTE_COLOR         (7'd0),
    .HALT                       (1'b0),
    .THROTTLE_COUNT_6502        (6'd0),
    .emulated_cartridge_select  (rv_cart_mode),
    .emulated_cartridge2_select (8'd0),
    .EMU_FLASH_REQUEST          (),
    .EMU_FLASH_SLAVE            (),
    .freezer_enable             (1'b0),
    .freezer_activate           (1'b0)
);

// ── Video: genlocked scandoubler -> OSD -> HDMI ─────────────────────────────────────────────
wire [7:0] hdmi_r, hdmi_g, hdmi_b;
wire       hdmi_hs, hdmi_vs, hdmi_de;
wire [7:0] sd_osd_x, sd_osd_y;
wire       sd_osd_win;

scandoubler_480p scandoubler (
    .clk_core  (clk_core),
    .rst_n     (hdmi_rst_n),
    .colour_in (video_b),
    .de_in     (~video_blank),
    .sof_in    (video_sof),
    .pixce     (video_pixce),
    .sio_act_in(1'b0),
    .sio_cmd_in(1'b0),
    .clk_pix   (clk_pix),
    .scanline_level(cfg_scanline),
    .h_offset  (8'd0),
    .r_out(hdmi_r), .g_out(hdmi_g), .b_out(hdmi_b),
    .hs_out(hdmi_hs), .vs_out(hdmi_vs), .de_out(hdmi_de),
    .osd_x(sd_osd_x), .osd_y(sd_osd_y), .osd_win(sd_osd_win)
);

// OSD strobes cross from clk_core to clk_pix as a toggle plus held data
reg        osd_tgl = 1'b0;
reg  [7:0] osd_data_h = 8'd0;
reg        osd_start_h = 1'b0;
always @(posedge clk_core) begin
    if (mcu_osd_strobe) begin
        osd_tgl     <= ~osd_tgl;
        osd_data_h  <= mcu_data_out;
        osd_start_h <= mcu_start;
    end
end
reg [2:0] osd_tgl_s = 3'b000;
always @(posedge clk_pix) osd_tgl_s <= {osd_tgl_s[1:0], osd_tgl};
wire osd_strobe_pix = osd_tgl_s[2] ^ osd_tgl_s[1];

wire [5:0] osd_r6, osd_g6, osd_b6;
wire       osd_status;
osd_u8g2 osd (
    .clk(clk_pix), .reset(!hdmi_rst_n),
    .data_in_strobe(osd_strobe_pix), .data_in_start(osd_start_h), .data_in(osd_data_h),
    .hs(hdmi_hs), .vs(hdmi_vs),
    .r_in(hdmi_r[7:2]), .g_in(hdmi_g[7:2]), .b_in(hdmi_b[7:2]),
    .r_out(osd_r6), .g_out(osd_g6), .b_out(osd_b6),
    .osd_status(osd_status)
);

reg [1:0] osd_stat_s = 2'b00;
always @(posedge clk_core) osd_stat_s <= {osd_stat_s[0], osd_status};
assign osd_active_core = osd_stat_s[1];

// debug boxes: 32 bits of the firmware's debug word as 16x16 boxes along the top of the picture
reg [11:0] dbx = 12'd0, dby = 12'd0;
reg        dbde_q = 1'b0, dbvs_q = 1'b0;
always @(posedge clk_pix) begin
    dbde_q <= hdmi_de; dbvs_q <= hdmi_vs;
    if (!hdmi_de) dbx <= 12'd0; else dbx <= dbx + 12'd1;
    if (dbde_q && !hdmi_de) dby <= dby + 12'd1;
    if (dbvs_q != hdmi_vs) dby <= 12'd0;
end
wire       dbox_on = `ifdef RC_DEBUG_BOXES hdmi_de && dby < 12'd16 && dbx < 12'd512 && dbx[3:0] != 4'd15 && dby[3:0] != 4'd15 `else 1'b0 `endif;
wire       dbox_bit = rv_dbg[dbx[8:4]];

// hs/vs/de follow the pixels through the OSD (its output is registered): align them with one register
reg [7:0] out_r = 8'd0, out_g = 8'd0, out_b = 8'd0;
reg       out_hs = 1'b0, out_vs = 1'b0, out_de = 1'b0;
always @(posedge clk_pix) begin
    out_r  <= dbox_on ? (dbox_bit ? 8'hFF : 8'h30) : {osd_r6, osd_r6[5:4]};
    out_g  <= dbox_on ? (dbox_bit ? 8'hFF : 8'h00) : {osd_g6, osd_g6[5:4]};
    out_b  <= dbox_on ? (dbox_bit ? 8'hFF : 8'h00) : {osd_b6, osd_b6[5:4]};
    out_hs <= hdmi_hs;
    out_vs <= hdmi_vs;
    out_de <= hdmi_de;
end

hdmi_audio_out #(.DVI_OUTPUT(1'b0), .NO_DATA_ISLANDS(1'b0)) hdmi (
    .clk_pix(clk_pix), .clk_5x(clk_5x), .rst_n(hdmi_rst_n),
    .r(out_r), .g(out_g), .b(out_b), .hs(out_hs), .vs(out_vs), .de(out_de),
    .audio_l(audio_l_pcm), .audio_r(audio_r_pcm),
    .tmds_p(tmds_d_p), .tmds_n(tmds_d_n), .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n)
);

endmodule
