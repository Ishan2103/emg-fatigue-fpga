// io_helpers.v - small board-side helpers: sample tick, button debounce, buzzer, 7-segment driver.
`timescale 1ns / 1ps

// ---------------------------------------------------------------------------
// sample_tick: one-cycle pulse at 200 Hz x speed-up (1, 2, 5 or 10, chosen by 'speed').
// ---------------------------------------------------------------------------
module sample_tick #(
    parameter CLK_HZ = 100_000_000,
    parameter FS     = 200
) (
    input  wire       clk,
    input  wire       rst,
    input  wire [1:0] speed,            // 00 = x1 (real time), 01 = x2, 10 = x5, 11 = x10
    output reg        tick
);
    localparam D1  = CLK_HZ / FS;
    localparam D2  = CLK_HZ / (FS * 2);
    localparam D5  = CLK_HZ / (FS * 5);
    localparam D10 = CLK_HZ / (FS * 10);

    reg [31:0] cnt;
    wire [31:0] div = (speed == 2'b00) ? D1 : (speed == 2'b01) ? D2 : (speed == 2'b10) ? D5 : D10;

    always @(posedge clk) begin
        if (rst) begin
            cnt <= 0; tick <= 1'b0;
        end else if (cnt >= div - 1) begin
            cnt <= 0; tick <= 1'b1;
        end else begin
            cnt <= cnt + 1'b1; tick <= 1'b0;
        end
    end
endmodule

// ---------------------------------------------------------------------------
// debounce: 2-flop synchroniser + stable-for-N-cycles filter (~10 ms at 100 MHz).
// ---------------------------------------------------------------------------
module debounce #(
    parameter N = 1_000_000
) (
    input  wire clk,
    input  wire btn_in,
    output reg  btn_out
);
    reg s0, s1;
    reg [31:0] cnt;
    initial begin s0 = 0; s1 = 0; cnt = 0; btn_out = 0; end
    always @(posedge clk) begin
        s0 <= btn_in; s1 <= s0;
        if (s1 == btn_out) cnt <= 0;
        else if (cnt == N - 1) begin btn_out <= s1; cnt <= 0; end
        else cnt <= cnt + 1'b1;
    end
endmodule

// ---------------------------------------------------------------------------
// buzzer: CAUTION -> short beep (0.1 s) once a second, FATIGUE -> beeping 0.5 s on / 0.5 s off.
//   ACTIVE = 1 : active buzzer (has its own oscillator) -> drive a plain level, gated on/off.
//                The Pine S7 buzzer is this type (the vendor example drives it with a level).
//   ACTIVE = 0 : passive buzzer -> gate a ~2 kHz square wave instead.
// ---------------------------------------------------------------------------
module buzzer #(
    parameter CLK_HZ  = 100_000_000,
    parameter TONE_HZ = 2000,
    parameter ACTIVE  = 1
) (
    input  wire       clk,
    input  wire       rst,
    input  wire [1:0] state,
    input  wire       mute,
    output wire       buzz
);
    localparam HALF = CLK_HZ / (2 * TONE_HZ);
    localparam SEC  = CLK_HZ;
    reg [31:0] tcnt, scnt;
    reg tone;
    always @(posedge clk) begin
        if (rst) begin tcnt <= 0; scnt <= 0; tone <= 0; end
        else begin
            if (tcnt >= HALF - 1) begin tcnt <= 0; tone <= ~tone; end else tcnt <= tcnt + 1'b1;
            if (scnt >= SEC - 1) scnt <= 0; else scnt <= scnt + 1'b1;
        end
    end
    wire gate = (state == 2'd3) ? (scnt < SEC / 2) :
                (state == 2'd2) ? (scnt < SEC / 10) : 1'b0;
    assign buzz = ACTIVE ? (gate & ~mute) : (gate & tone & ~mute);
endmodule

// ---------------------------------------------------------------------------
// seg7_display: multiplexed 4-digit display, ~1 kHz refresh.
//   digit 3 : state letter  C = calibrate, n = normal, A = alert (caution), F = fatigue
//   digit 2 : '-'
//   digit 1 : blank
//   digit 0 : score 0..6
// Segment order {g,f,e,d,c,b,a}. Set the *_ACTIVE_LOW parameters to match the board.
// ---------------------------------------------------------------------------
module seg7_display #(
    parameter CLK_HZ          = 100_000_000,
    parameter SEG_ACTIVE_LOW  = 1,
    parameter DIG_ACTIVE_LOW  = 1
) (
    input  wire       clk,
    input  wire       rst,
    input  wire [1:0] state,
    input  wire [2:0] score,
    output wire [6:0] seg,              // {g,f,e,d,c,b,a}
    output wire [3:0] an                // digit enables, an[0] = rightmost
);
    localparam REFRESH = CLK_HZ / 4000; // each digit lit for 0.25 ms
    reg [31:0] cnt;
    reg [1:0]  sel;
    always @(posedge clk) begin
        if (rst) begin cnt <= 0; sel <= 0; end
        else if (cnt >= REFRESH - 1) begin cnt <= 0; sel <= sel + 1'b1; end
        else cnt <= cnt + 1'b1;
    end

    // segment patterns, active high, {g,f,e,d,c,b,a}
    function [6:0] digit_pat(input [2:0] d);
        case (d)
            3'd0: digit_pat = 7'b0111111;
            3'd1: digit_pat = 7'b0000110;
            3'd2: digit_pat = 7'b1011011;
            3'd3: digit_pat = 7'b1001111;
            3'd4: digit_pat = 7'b1100110;
            3'd5: digit_pat = 7'b1101101;
            3'd6: digit_pat = 7'b1111101;
            default: digit_pat = 7'b1000000;
        endcase
    endfunction
    function [6:0] state_pat(input [1:0] s);
        case (s)
            2'd0: state_pat = 7'b0111001;   // C
            2'd1: state_pat = 7'b1010100;   // n
            2'd2: state_pat = 7'b1110111;   // A
            default: state_pat = 7'b1110001; // F
        endcase
    endfunction

    reg [6:0] pat;
    always @(*) begin
        case (sel)
            2'd0: pat = digit_pat(score);
            2'd1: pat = 7'b0000000;
            2'd2: pat = 7'b1000000;         // '-'
            default: pat = state_pat(state);
        endcase
    end
    // Digit-select wiring measured on the real Pine S7 board (the vendor net names do not match
    // the silkscreen): an[2] lights DIS4, an[3] DIS3, an[0] DIS2, an[1] DIS1 (DIS1 = leftmost).
    reg [3:0] an_hi;
    always @(*) begin
        case (sel)
            2'd0: an_hi = 4'b0100;          // score  -> DIS4 (rightmost)
            2'd1: an_hi = 4'b1000;          // blank  -> DIS3
            2'd2: an_hi = 4'b0001;          // '-'    -> DIS2
            default: an_hi = 4'b0010;       // state  -> DIS1 (leftmost)
        endcase
    end
    assign seg = SEG_ACTIVE_LOW ? ~pat   : pat;
    assign an  = DIG_ACTIVE_LOW ? ~an_hi : an_hi;
endmodule
