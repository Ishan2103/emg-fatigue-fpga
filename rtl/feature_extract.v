// feature_extract.v
// Splits the sample stream into windows of 2^LOG2WIN samples and computes, per window:
//   MAV = (sum of |y|) >> LOG2WIN            mean absolute value -> amplitude (rises with fatigue)
//   ZCR = number of sign changes between samples outside +/-DEADBAND
//         (sign state resets at each window start) -> frequency proxy (falls with fatigue)
// win_valid pulses for one cycle when a window finishes; mav/zcr hold until the next window.
// Matches golden_model.features() bit for bit.
`timescale 1ns / 1ps
module feature_extract #(
    parameter LOG2WIN  = 7,             // 128-sample window = 0.64 s at 200 Hz
    parameter DEADBAND = 4
) (
    input  wire              clk,
    input  wire              rst,
    input  wire              in_valid,
    input  wire signed [9:0] y,
    output reg               win_valid,
    output reg         [8:0] mav,       // up to 256
    output reg         [7:0] zcr        // at most 127 crossings per window
);
    localparam SUMW = LOG2WIN + 10;

    reg  [LOG2WIN-1:0] cnt;             // position inside the window
    reg  [SUMW-1:0]    sum_abs;
    reg  [7:0]         zc;
    reg  [1:0]         st;              // 00 = none yet, 01 = last was positive, 10 = last was negative

    wire [9:0] absy  = y[9] ? (~y + 1'b1) : y;   // |y|, -256 -> 256 fits in 10 bits unsigned
    wire       pos   = (y >  DEADBAND);
    wire       neg   = (y < -DEADBAND);

    // value of the counters *including* the current sample
    wire [SUMW-1:0] sum_next = sum_abs + absy;
    wire            zc_event    = (pos && st == 2'b10) || (neg && st == 2'b01);
    wire [7:0]      zc_next  = zc + zc_event;
    wire [1:0]      st_next  = pos ? 2'b01 : (neg ? 2'b10 : st);

    always @(posedge clk) begin
        if (rst) begin
            cnt <= 0; sum_abs <= 0; zc <= 0; st <= 2'b00;
            win_valid <= 1'b0; mav <= 9'd0; zcr <= 8'd0;
        end else begin
            win_valid <= 1'b0;
            if (in_valid) begin
                if (&cnt) begin                         // last sample of the window
                    // Explicitly 9 bits. sum_next is SUMW = LOG2WIN+10 bits, so the shifted
                    // value is 10 bits wide, but |y| <= 256 (y is the 10-bit signed output of
                    // dc_remove fed from 8-bit samples), so the sum is at most 128*256 = 2^15
                    // and MAV is at most 256. The 10th bit is therefore unreachable, and
                    // slicing 9 bits here says so rather than letting a silent truncation sit
                    // in the code. MAV[8] is still reported in the status byte as a guard.
                    mav       <= sum_next[LOG2WIN+8:LOG2WIN];
                    zcr       <= zc_next;
                    win_valid <= 1'b1;
                    sum_abs   <= 0;
                    zc        <= 0;
                    st        <= 2'b00;                 // golden model restarts the sign state per window
                end else begin
                    sum_abs   <= sum_next;
                    zc        <= zc_next;
                    st        <= st_next;
                end
                cnt <= cnt + 1'b1;
            end
        end
    end
endmodule
