// fatigue_fsm.v
// Decides fatigue from the per-window MAV and ZCR. Matches golden_model.run() bit for bit.
//
//  CALIBRATE : the first CAL = 8 windows set the subject's own baseline
//              MAV0 = sum(MAV) >> 3,  ZCR0 = sum(ZCR) >> 3
//  MONITOR   : smooth over the last SM = 4 windows (sum >> 2) and score 0..6:
//              +1 for each MAV threshold exceeded  (defaults x9/8, x5/4, x11/8 of MAV0)
//              +1 for each ZCR threshold undershot (defaults x15/16, x7/8, x13/16 of ZCR0)
//  CAUTION   : score >= caution_score for hold consecutive windows (latched)
//  FATIGUE   : score >= fatigue_score for hold consecutive windows (latched until reset)
// FATIGUE needs at least one frequency point, so an amplitude rise alone
// (which can also mean "pushing harder") is never called fatigue.
//
// Thresholds are programmable over AXI4-Lite rather than hard-coded. Each one is a Q8
// numerator over a fixed denominator of 256, so a compare reads
//     smoothed * 256   vs   baseline * numerator
// Still no divider: the x256 is a shift. The Q8 form is exactly equivalent to the original
// small-constant form at the default values, because both sides scale by the same factor:
//     ms*8  > mav0*9   ->  ms*256 > mav0*288   (x32)
//     ms*4  > mav0*5   ->  ms*256 > mav0*320   (x64)
//     ms*8  > mav0*11  ->  ms*256 > mav0*352   (x32)
//     zs*16 < zcr0*15  ->  zs*256 < zcr0*240   (x16)
//     zs*8  < zcr0*7   ->  zs*256 < zcr0*224   (x32)
//     zs*16 < zcr0*13  ->  zs*256 < zcr0*208   (x16)
// so the defaults still match golden_model.run() bit for bit.
`timescale 1ns / 1ps
module fatigue_fsm #(
    parameter CAL = 8                   // must be 8 (sum >> 3)
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       win_valid,
    input  wire [8:0] mav,
    input  wire [7:0] zcr,
    // programmable thresholds, Q8 numerators over a denominator of 256
    input  wire [9:0] thr_mav_1,        // default 288 = x9/8
    input  wire [9:0] thr_mav_2,        // default 320 = x5/4
    input  wire [9:0] thr_mav_3,        // default 352 = x11/8
    input  wire [9:0] thr_zcr_1,        // default 240 = x15/16
    input  wire [9:0] thr_zcr_2,        // default 224 = x7/8
    input  wire [9:0] thr_zcr_3,        // default 208 = x13/16
    input  wire [2:0] caution_score,    // default 3
    input  wire [2:0] fatigue_score,    // default 4
    input  wire [2:0] hold,             // default 4
    output reg  [2:0] score,
    output reg  [1:0] state,
    output reg        out_valid,        // pulses one cycle after win_valid with score/state updated
    output reg  [8:0] mav0,
    output reg  [7:0] zcr0
);
    localparam ST_CAL = 2'd0, ST_MON = 2'd1, ST_CAUTION = 2'd2, ST_FATIGUE = 2'd3;

    reg [3:0]  k;                       // window index, saturates at 15 (only k<8 and k<11 matter)
    reg [11:0] mav_acc;                 // calibration sums: 8 x 9 bits
    reg [10:0] zcr_acc;
    reg [8:0]  mh1, mh2, mh3;           // previous three MAV values (history)
    reg [7:0]  zh1, zh2, zh3;
    reg [2:0]  run_c, run_f;            // consecutive-window counters (saturating)

    // ---- smoothed values over the current + last 3 windows ----
    wire [10:0] mav_sum4 = mav + mh1 + mh2 + mh3;
    wire [9:0]  zcr_sum4 = zcr + zh1 + zh2 + zh3;
    wire [8:0]  ms = mav_sum4[10:2];
    wire [7:0]  zs = zcr_sum4[9:2];

    // ---- threshold compares ----
    // left side is a shift (x256), right side is 9b x 10b -> 19b, carried in 20 bits
    wire [19:0] ms_x256 = {ms, 8'b0};
    wire [19:0] zs_x256 = {zs, 8'b0};
    wire [19:0] m0_20   = mav0;
    wire [19:0] z0_20   = zcr0;

    wire m1 = ms_x256 > (m0_20 * thr_mav_1);
    wire m2 = ms_x256 > (m0_20 * thr_mav_2);
    wire m3 = ms_x256 > (m0_20 * thr_mav_3);
    wire z1 = zs_x256 < (z0_20 * thr_zcr_1);
    wire z2 = zs_x256 < (z0_20 * thr_zcr_2);
    wire z3 = zs_x256 < (z0_20 * thr_zcr_3);
    wire [2:0] score_now = m1 + m2 + m3 + z1 + z2 + z3;

    // baseline as it will be at the end of calibration (window 7 adds the last value)
    wire [11:0] mav_acc_next = mav_acc + mav;
    wire [10:0] zcr_acc_next = zcr_acc + zcr;

    wire [2:0] run_c_next = (score_now >= caution_score) ? ((run_c == 3'd7) ? run_c : run_c + 1'b1) : 3'd0;
    wire [2:0] run_f_next = (score_now >= fatigue_score) ? ((run_f == 3'd7) ? run_f : run_f + 1'b1) : 3'd0;

    always @(posedge clk) begin
        if (rst) begin
            k <= 0; mav_acc <= 0; zcr_acc <= 0; mav0 <= 0; zcr0 <= 0;
            mh1 <= 0; mh2 <= 0; mh3 <= 0; zh1 <= 0; zh2 <= 0; zh3 <= 0;
            run_c <= 0; run_f <= 0;
            score <= 0; state <= ST_CAL; out_valid <= 1'b0;
        end else begin
            out_valid <= win_valid;
            if (win_valid) begin
                // history shift register (always runs, so at k = 11 it holds windows 8..10)
                mh3 <= mh2; mh2 <= mh1; mh1 <= mav;
                zh3 <= zh2; zh2 <= zh1; zh1 <= zcr;
                if (k != 4'd15) k <= k + 1'b1;

                if (k < CAL) begin
                    // ---------------- CALIBRATE ----------------
                    mav_acc <= mav_acc_next;
                    zcr_acc <= zcr_acc_next;
                    if (k == CAL-1) begin
                        mav0 <= mav_acc_next[11:3];
                        zcr0 <= zcr_acc_next[10:3];
                    end
                    score <= 0;
                    state <= ST_CAL;
                end else if (k < CAL + 3) begin
                    // ---- MONITOR, smoothing buffer not yet full (golden: score = 0) ----
                    score <= 0;
                    state <= (state == ST_CAL) ? ST_MON : state;
                end else begin
                    // ---------------- MONITOR / CAUTION / FATIGUE ----------------
                    score <= score_now;
                    run_c <= run_c_next;
                    run_f <= run_f_next;
                    if (run_f_next >= hold)
                        state <= ST_FATIGUE;
                    else if (run_c_next >= hold && state < ST_CAUTION)
                        state <= ST_CAUTION;
                    else if (state == ST_CAL)
                        state <= ST_MON;
                end
            end
        end
    end
endmodule
