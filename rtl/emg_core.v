// emg_core.v
// The signal-processing chain: ROM player -> DC removal -> MAV/ZCR features -> fatigue FSM.
// Everything is driven by the 'tick' pulse (one per sample), so the same core runs at
// real time on the board and much faster in simulation.
`timescale 1ns / 1ps
module emg_core #(
    parameter DEPTH     = 24064,
    parameter INIT_FILE = "emg_ch5.hex"
) (
    input  wire              clk,
    input  wire              rst,
    input  wire              tick,
    output wire signed [7:0] sample,
    output wire              sample_valid,
    output wire signed [9:0] y,
    output wire              y_valid,         // pulses one cycle after sample_valid, when y is updated
    output wire              win_valid,
    output wire        [8:0] mav,
    output wire        [7:0] zcr,
    output wire        [2:0] score,
    output wire        [1:0] state,
    output wire              result_valid,
    output wire        [8:0] mav0,
    output wire        [7:0] zcr0,
    output wire              done
);
    emg_rom_player #(.DEPTH(DEPTH), .INIT_FILE(INIT_FILE)) u_rom (
        .clk(clk), .rst(rst), .tick(tick),
        .sample(sample), .sample_valid(sample_valid), .done(done));

    dc_remove u_dc (
        .clk(clk), .rst(rst), .in_valid(sample_valid), .x(sample),
        .out_valid(y_valid), .y(y));

    feature_extract #(.LOG2WIN(7), .DEADBAND(4)) u_feat (
        .clk(clk), .rst(rst), .in_valid(y_valid), .y(y),
        .win_valid(win_valid), .mav(mav), .zcr(zcr));

    // Thresholds are tied to their defaults here. The AXI4-Lite version of the IP
    // (emg_core_axi.v) drives these from the register block instead.
    fatigue_fsm u_fsm (
        .clk(clk), .rst(rst), .win_valid(win_valid), .mav(mav), .zcr(zcr),
        .thr_mav_1(10'd288), .thr_mav_2(10'd320), .thr_mav_3(10'd352),
        .thr_zcr_1(10'd240), .thr_zcr_2(10'd224), .thr_zcr_3(10'd208),
        .caution_score(3'd3), .fatigue_score(3'd4), .hold(3'd4),
        .score(score), .state(state), .out_valid(result_valid),
        .mav0(mav0), .zcr0(zcr0));
endmodule
