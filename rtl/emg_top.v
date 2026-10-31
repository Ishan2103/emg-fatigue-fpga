// emg_top.v - board top level for the Pine S7 (Spartan-7 XC7S15).
//
// Controls
//   btn_rst   : restart playback and recalibrate (debounced)
//   sw[1:0]   : playback speed 00 = x1 real time, 01 = x2, 10 = x5, 11 = x10
//   sw[14]    : UART payload 0 = one RESULT frame per window, 1 = one ENVELOPE frame per sample
//   sw[15]    : mute buzzer
// Outputs
//   led[5:0]  : score bar (thermometer, 0..6 LEDs)
//   led[7]    : UART frame dropped (should never light; see emg_uart_report.v)
//   led[12]   : calibrating     led[13] : monitoring (normal)
//   led[14]   : CAUTION          led[15] : FATIGUE
//   led[11]   : recording finished
//   led[10]   : heartbeat (blinks on every window, shows the design is alive)
//   7-seg     : state letter (C / n / A / F) and score
//   buzzer    : short beep on CAUTION, beeping on FATIGUE
//
// Board facts (from the manufacturer's master XDC and example projects, github.com/fpgatechsolution/PINE-S7):
//   clock 100 MHz on G11 | push buttons are ACTIVE-LOW (read 0 when pressed)
//   7-segment segments and digit selects are ACTIVE-LOW | decimal point off = 1
//   buzzer is an ACTIVE buzzer (the example drives it with a plain level, no tone)
//   DISP1 is the leftmost digit, DISP4 the rightmost -> an[3] = DISP1 ... an[0] = DISP4
`timescale 1ns / 1ps
module emg_top #(
    parameter CLK_HZ         = 100_000_000,
    parameter BTN_ACTIVE_LOW = 1,
    parameter SEG_ACTIVE_LOW = 1,
    parameter DIG_ACTIVE_LOW = 1,
    parameter ACTIVE_BUZZER  = 1,
    parameter DEBOUNCE_N     = 1_000_000,
    parameter UART_BAUD      = 115_200,
    parameter INIT_FILE      = "emg_ch5.hex"
) (
    input  wire        clk,
    input  wire        btn_rst,
    input  wire [15:0] sw,
    output wire [15:0] led,
    output wire [6:0]  seg,
    output wire [3:0]  an,
    output wire        dp,
    output wire        buzzer_out,
    output wire        uart_tx_pin
);
    assign dp = SEG_ACTIVE_LOW ? 1'b1 : 1'b0;      // decimal point always off

    // ---------------- reset ----------------
    wire btn_db;
    debounce #(.N(DEBOUNCE_N)) u_db (.clk(clk), .btn_in(BTN_ACTIVE_LOW ? ~btn_rst : btn_rst), .btn_out(btn_db));

    // Short power-on reset. The declaration initialiser is deliberate: on Spartan-7 it
    // becomes the flip-flop's INIT value, loaded when the bitstream is configured, so the
    // design starts in reset on its own without K1 being pressed. This is an FPGA idiom -
    // an ASIC flow ignores initialisers, and a port would need a real reset pin here.
    // The IP block (emg_core_axi) has no initialisers and takes rst as an input, so only
    // this board wrapper depends on it.
    reg [3:0] por = 4'hF;
    always @(posedge clk) if (por != 0) por <= por - 1'b1;
    wire rst = btn_db | (por != 0);

    // ---------------- processing ----------------
    wire tick;
    sample_tick #(.CLK_HZ(CLK_HZ)) u_tick (.clk(clk), .rst(rst), .speed(sw[1:0]), .tick(tick));

    wire signed [7:0] sample;
    wire signed [9:0] y;
    wire        sample_valid, y_valid, win_valid, result_valid, done;
    wire [8:0]  mav, mav0;
    wire [7:0]  zcr, zcr0;
    wire [2:0]  score;
    wire [1:0]  state;

    emg_core #(.INIT_FILE(INIT_FILE)) u_core (
        .clk(clk), .rst(rst), .tick(tick),
        .sample(sample), .sample_valid(sample_valid), .y(y), .y_valid(y_valid),
        .win_valid(win_valid), .mav(mav), .zcr(zcr),
        .score(score), .state(state), .result_valid(result_valid),
        .mav0(mav0), .zcr0(zcr0), .done(done));

    // ---------------- outputs ----------------
    // declared before use: some Icarus builds reject a continuous assignment whose
    // right-hand side names a wire that is only declared further down the file
    wire uart_busy, uart_dropped;

    reg heartbeat;
    always @(posedge clk) if (rst) heartbeat <= 0; else if (result_valid) heartbeat <= ~heartbeat;

    wire [5:0] bar = (6'b111111 >> (3'd6 - score));   // score n -> n LEDs on

    assign led[5:0]  = bar;
    assign led[6]    = 1'b0;
    assign led[7]    = uart_dropped;
    assign led[9:8]  = 2'b0;
    assign led[10]   = heartbeat;
    assign led[11]   = done;
    assign led[12]   = (state == 2'd0);
    assign led[13]   = (state == 2'd1);
    assign led[14]   = (state == 2'd2);
    assign led[15]   = (state == 2'd3);

    seg7_display #(.CLK_HZ(CLK_HZ), .SEG_ACTIVE_LOW(SEG_ACTIVE_LOW), .DIG_ACTIVE_LOW(DIG_ACTIVE_LOW)) u_seg (
        .clk(clk), .rst(rst), .state(state), .score(score), .seg(seg), .an(an));

    buzzer #(.CLK_HZ(CLK_HZ), .ACTIVE(ACTIVE_BUZZER)) u_buz (.clk(clk), .rst(rst), .state(state), .mute(sw[15]), .buzz(buzzer_out));

    // ---------------- UART report ----------------
    // 8N1 at UART_BAUD on uart_tx_pin. sw[14] picks the payload.
    emg_uart_report #(.CLK_HZ(CLK_HZ), .BAUD(UART_BAUD)) u_uart (
        .clk(clk), .rst(rst),
        .result_valid(result_valid), .mav(mav), .zcr(zcr), .score(score), .state(state),
        .y_valid(y_valid), .y(y),
        .mode(sw[14]),
        .tx(uart_tx_pin), .busy(uart_busy), .dropped(uart_dropped));
endmodule
