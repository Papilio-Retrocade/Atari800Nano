# Gowin build script - Atari 800 / 5200 on the Papilio Retrocade (GW2A-LV18PG256C8/I7)
#   gw_sh build_retrocade.tcl     (Gowin 1.9.11.03)
# Output: impl/atari800_retrocade/pnr/atari800_retrocade.fs

set tang_dir [file normalize [file dirname [info script]]]
set rtl_dir  [file normalize "$tang_dir/rtl"]
set src_dir  "$tang_dir/src"
set rc_dir   "$tang_dir/src/retrocade"

create_project -name {atari800_retrocade} -dir "$tang_dir/impl" -pn GW2A-LV18PG256C8/I7 -device_version C -force

# hex files the sources read with $readmemh
file mkdir "$tang_dir/impl/atari800_retrocade"
file copy -force "$rc_dir/atari800_xml.hex" "$tang_dir/impl/atari800_retrocade/"
foreach n {0 1 2 3} { file copy -force "$rc_dir/fw_lane$n.hex" "$tang_dir/impl/atari800_retrocade/" }

add_file "$rtl_dir/common/a8core/atari800core.vhd"
add_file "$rtl_dir/common/a8core/atari800core_simple_sdram.vhd"
add_file "$rtl_dir/common/a8core/internalromram.vhd"
add_file "$rtl_dir/common/a8core/cart_logic.vhd"
add_file "$rtl_dir/common/a8core/covox.vhd"
add_file "$rtl_dir/common/a8core/cpu.vhd"
add_file "$rtl_dir/common/a8core/cpu_65xx.vhd"
add_file "$rtl_dir/common/a8core/freezer_logic.vhd"
add_file "$src_dir/address_decoder.vhdl"
add_file "$rtl_dir/common/a8core/antic.vhdl"
add_file "$rtl_dir/common/a8core/antic_counter.vhdl"
add_file "$rtl_dir/common/a8core/antic_dma_clock.vhdl"
add_file "$rtl_dir/common/a8core/enable_divider.vhdl"
add_file "$rtl_dir/common/a8core/gtia.vhdl"
add_file "$rtl_dir/common/a8core/gtia_palette.vhdl"
add_file "$rtl_dir/common/a8core/gtia_player.vhdl"
add_file "$rtl_dir/common/a8core/gtia_priority.vhdl"
add_file "$rtl_dir/common/a8core/irq_glue.vhdl"
add_file "$rtl_dir/common/a8core/pbi_rom.vhdl"
add_file "$rtl_dir/common/a8core/pia.vhdl"
add_file "$rtl_dir/common/a8core/pokey.vhdl"
add_file "$rtl_dir/common/a8core/pokey_countdown_timer.vhdl"
add_file "$rtl_dir/common/a8core/pokey_keyboard_scanner.vhdl"
add_file "$rtl_dir/common/a8core/pokey_mixer.vhdl"
add_file "$rtl_dir/common/a8core/pokey_mixer_mux.vhdl"
add_file "$rtl_dir/common/a8core/pokey_noise_filter.vhdl"
add_file "$rtl_dir/common/a8core/pokey_poly_17_9.vhdl"
add_file "$rtl_dir/common/a8core/pokey_poly_4.vhdl"
add_file "$rtl_dir/common/a8core/pokey_poly_5.vhdl"
add_file "$rtl_dir/common/a8core/pot_from_signed.vhdl"
add_file "$rtl_dir/common/a8core/reg_file.vhdl"
add_file "$rtl_dir/common/a8core/shared_enable.vhdl"
add_file "$rtl_dir/common/a8core/simple_counter.vhdl"
add_file "$rtl_dir/common/a8core/ultime.vhdl"
add_file "$src_dir/vbxe_stub.vhdl"
add_file "$rtl_dir/common/a8core/vbxe_blitter.vhdl"
add_file "$rtl_dir/common/a8core/wide_delay_line.vhdl"
add_file "$rtl_dir/common/components/syncreset_enable_divider.vhd"
add_file "$rtl_dir/common/components/complete_address_decoder.vhdl"
add_file "$rtl_dir/common/components/delay_line.vhdl"
add_file "$rtl_dir/common/components/generic_ram_infer.vhdl"
add_file "$rtl_dir/common/components/latch_delay_line.vhdl"
add_file "$rtl_dir/common/components/mult_infer.vhdl"
add_file "$rtl_dir/common/components/simple_low_pass_filter.vhdl"
add_file "$rtl_dir/common/components/synchronizer.vhdl"
add_file "$src_dir/bram.vhd"
add_file "$src_dir/scandoubler_480p.sv"
add_file "$src_dir/hdmi2/audio_clock_regeneration_packet.sv"
add_file "$src_dir/hdmi2/audio_info_frame.sv"
add_file "$src_dir/hdmi2/audio_sample_packet.sv"
add_file "$src_dir/hdmi2/auxiliary_video_information_info_frame.sv"
add_file "$src_dir/hdmi2/hdmi.sv"
add_file "$src_dir/hdmi2/packet_assembler.sv"
add_file "$src_dir/hdmi2/packet_picker.sv"
add_file "$src_dir/hdmi2/serializer.sv"
add_file "$src_dir/hdmi2/source_product_description_info_frame.sv"
add_file "$src_dir/hdmi2/tmds_channel.sv"
add_file "$rtl_dir/common/components/sdram_statemachine.vhdl"

# Retrocade top, PLLs, HDMI output (ELVDS), Companion blocks
add_file "$rc_dir/rpll_108m.v"
add_file "$rc_dir/rpll_287m.v"
add_file "$rc_dir/hdmi_audio_out.sv"
add_file "$rtl_dir/common/sioemu/sio_handler.vhdl"
add_file "$src_dir/fifo_transmit.vhd"
add_file "$src_dir/fifo_receive.vhd"
add_file "$src_dir/picorv32.v"
add_file "$src_dir/fw_bram.v"
add_file "$rc_dir/rv_sys.v"
add_file "$rc_dir/atari_sysctrl.v"
add_file "$rc_dir/atari_rom_loader.sv"
add_file "$rc_dir/hid_keys.sv"
add_file "$rc_dir/atari800_retrocade.sv"
add_file "$rc_dir/companion/hid.v"
add_file "$rc_dir/companion/mcu_spi.v"
add_file "$rc_dir/companion/osd_u8g2.v"
add_file "$rc_dir/companion/sd_card.v"
add_file "$rc_dir/companion/sd_rw.v"
add_file "$rc_dir/companion/sdcmd_ctrl.v"
add_file "$rc_dir/companion/sector_dpram.v"
add_file "$src_dir/usb_to_atari800.sv"

add_file "$tang_dir/constraints/retrocade/atari800.cst"
add_file "$tang_dir/constraints/retrocade/atari800.sdc"

set_option -synthesis_tool gowinsynthesis
set_option -output_base_name atari800_retrocade
set_option -verilog_std sysv2017
set_option -vhdl_std vhd2008
set_option -top_module atari800_retrocade
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -use_jtag_as_gpio 0
set_option -use_ready_as_gpio 0
set_option -use_done_as_gpio 0
set_option -use_reconfign_as_gpio 0
set_option -use_mode_as_gpio 0
set_option -use_i2c_as_gpio 0
set_option -use_cpu_as_gpio 0
set_option -rw_check_on_ram 0
set_option -user_code 00000001
set_option -multi_boot 0
set_option -mspi_jump 0
set_option -place_option 1
set_option -route_option 1
set_option -ireg_in_iob 1
set_option -oreg_in_iob 1
set_option -ioreg_in_iob 1

run all
