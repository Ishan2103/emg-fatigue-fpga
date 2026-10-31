// emg_uart_report.v - packs the detector's output into UART frames and sends them.
//
// Two frame formats, chosen by 'mode':
//
//   mode = 0  RESULT frame, one per window (every 128 samples, 0.64 s of real time)
//     byte 0 : 0xA5  sync
//     byte 1 : window index, 0..187, wraps at 256
//     byte 2 : MAV, low 8 bits
//     byte 3 : ZCR
//     byte 4 : status = {2'b00, MAV[8], score[2:0], state[1:0]}
//     byte 5 : checksum = byte1 ^ byte2 ^ byte3 ^ byte4
//
//   mode = 1  ENVELOPE frame, one per sample (200 Hz x the speed-up switch)
//     byte 0 : 0x5A  sync
//     byte 1 : |y| low 8 bits        (y is the DC-removed sample, so |y| is the rectified envelope)
//     byte 2 : {6'b0, |y|[9:8]}
//     byte 3 : checksum = byte1 ^ byte2
//
// Two sync bytes rather than one so a listener can tell the formats apart, and a checksum
// because a long jumper to a USB-serial adapter picks up noise.
//
// Timing headroom at 115200 baud (one byte = 10 bit periods = 86.8 us):
//   RESULT   6 bytes = 0.52 ms, sent once per window. Shortest window is 64 ms at the x10
//            speed setting, so about 120x headroom.
//   ENVELOPE 4 bytes = 0.35 ms, sent once per sample. Shortest sample period is 0.5 ms at
//            x10, so it fits, but only just. At x1 it is 5 ms, which is comfortable.
// If a frame is ever requested while one is still going out, uart_seq drops it and raises
// 'dropped' instead of corrupting the stream.
`timescale 1ns / 1ps
module emg_uart_report #(
    parameter CLK_HZ = 100_000_000,
    parameter BAUD   = 115_200
) (
    input  wire              clk,
    input  wire              rst,
    // per-window results from the fatigue FSM
    input  wire              result_valid,
    input  wire        [8:0] mav,
    input  wire        [7:0] zcr,
    input  wire        [2:0] score,
    input  wire        [1:0] state,
    // per-sample stream from the DC-removal stage
    input  wire              y_valid,
    input  wire signed [9:0] y,
    // 0 = one RESULT frame per window, 1 = one ENVELOPE frame per sample
    input  wire              mode,
    output wire              tx,
    output wire              busy,
    output wire              dropped
);
    // ---------------- window counter ----------------
    reg [7:0] win;
    always @(posedge clk) begin
        if (rst)                win <= 8'd0;
        else if (result_valid)  win <= win + 8'd1;
    end

    // ---------------- RESULT frame ----------------
    wire [7:0] status = {2'b00, mav[8], score, state};
    wire [7:0] res_chk = win ^ mav[7:0] ^ zcr ^ status;
    wire [47:0] res_frame = {res_chk, status, zcr, mav[7:0], win, 8'hA5};

    // ---------------- ENVELOPE frame ----------------
    // rectify: |y| of a 10-bit signed value needs 10 bits (y = -512 -> 512)
    wire [9:0] env = y[9] ? (~y[9:0] + 10'd1) : y[9:0];
    wire [7:0] env_lo = env[7:0];
    wire [7:0] env_hi = {6'b0, env[9:8]};
    wire [7:0] env_chk = env_lo ^ env_hi;
    wire [47:0] env_frame = {16'h0000, env_chk, env_hi, env_lo, 8'h5A};

    // ---------------- frame select ----------------
    wire        start  = mode ? y_valid : result_valid;
    wire [3:0]  nbytes = mode ? 4'd4 : 4'd6;
    wire [47:0] frame  = mode ? env_frame : res_frame;

    // ---------------- sequencer + transmitter ----------------
    wire [7:0] tx_data;
    wire       tx_start, tx_busy, tx_done;

    uart_seq #(.MAXB(6)) u_seq (
        .clk(clk), .rst(rst),
        .start(start), .nbytes(nbytes), .data(frame),
        .tx_data(tx_data), .tx_start(tx_start),
        .tx_busy(tx_busy), .tx_done(tx_done),
        .busy(busy), .dropped(dropped));

    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (
        .clk(clk), .rst(rst),
        .tx_start(tx_start), .tx_data(tx_data),
        .tx(tx), .busy(tx_busy), .tx_done(tx_done));
endmodule
