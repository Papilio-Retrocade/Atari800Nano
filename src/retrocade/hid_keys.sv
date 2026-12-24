// hid_keys.sv - turns the key events of the Companion hid block (one event per key press / release:
// usb_kbd[7] = 1 for a release, usb_kbd[6:0] = USB HID usage; modifier keys arrive as 0x68..0x6F =
// LCtrl, LShift, LAlt, LGUI, RCtrl, RShift, RAlt, RGUI) into the "keys held" view that
// usb_to_atari800 expects: a modifier byte and up to four held key codes.
module hid_keys (
    input  wire       clk,
    input  wire       resetn,
    input  wire [7:0] usb_kbd,
    input  wire       kbd_strobe,       // toggles with each event
    output reg  [7:0] key_mod,          // {RGui,RAlt,RShft,RCtrl,LGui,LAlt,LShft,LCtrl}
    output reg  [7:0] key1, key2, key3, key4
);

reg strobe_d;
wire ev = kbd_strobe != strobe_d;
wire       rel  = usb_kbd[7];
wire [6:0] code = usb_kbd[6:0];
wire       is_mod = code >= 7'h68 && code <= 7'h6F;
wire [2:0] mod_bit = code[2:0] - 3'd0;   // 0x68 -> 0 ... 0x6F -> 7 (low three bits of 0x68..0x6F are 0..7)

always @(posedge clk) begin
    strobe_d <= kbd_strobe;
    if (!resetn) begin
        key_mod <= 8'd0; key1 <= 8'd0; key2 <= 8'd0; key3 <= 8'd0; key4 <= 8'd0;
        strobe_d <= kbd_strobe;
    end else if (ev) begin
        if (is_mod) begin
            key_mod[mod_bit] <= !rel;
        end else if (rel) begin
            if (key1 == {1'b0, code}) key1 <= 8'd0;
            if (key2 == {1'b0, code}) key2 <= 8'd0;
            if (key3 == {1'b0, code}) key3 <= 8'd0;
            if (key4 == {1'b0, code}) key4 <= 8'd0;
        end else if (code != 7'd0 &&
                     key1 != {1'b0, code} && key2 != {1'b0, code} &&
                     key3 != {1'b0, code} && key4 != {1'b0, code}) begin
            if      (key1 == 8'd0) key1 <= {1'b0, code};
            else if (key2 == 8'd0) key2 <= {1'b0, code};
            else if (key3 == 8'd0) key3 <= {1'b0, code};
            else if (key4 == 8'd0) key4 <= {1'b0, code};
        end
    end
end

endmodule
