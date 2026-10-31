// tb_emg_core.v - self-checking testbench for the processing chain.
// Plays the whole recording (a tick every 4 clocks so it runs fast) and compares every
// window's {MAV, ZCR, score, state} against golden_ch5.hex from the Python golden model.
// Writes tb_emg_core.vcd for Surfer.
// Data files are opened by bare name: Vivado copies them into its simulation folder;
// run_sim.sh passes the rom/ paths with -D for Icarus.
`timescale 1ns / 1ps
`ifndef ROM_FILE
  `define ROM_FILE "emg_ch5.hex"
`endif
`ifndef GOLDEN_FILE
  `define GOLDEN_FILE "golden_ch5.hex"
`endif
`ifndef DEPTH
  `define DEPTH 24064
`endif
module tb_emg_core;
    localparam DEPTH = `DEPTH;
    localparam NWIN  = DEPTH / 128;

    reg clk = 0, rst = 1, tick = 0;
    always #5 clk = ~clk;                 // 100 MHz

    wire signed [7:0] sample;
    wire signed [9:0] y;
    wire        sample_valid, win_valid, result_valid, done;
    wire [8:0]  mav, mav0;
    wire [7:0]  zcr, zcr0;
    wire [2:0]  score;
    wire [1:0]  state;

    emg_core #(.DEPTH(DEPTH), .INIT_FILE(`ROM_FILE)) dut (
        .clk(clk), .rst(rst), .tick(tick),
        .sample(sample), .sample_valid(sample_valid), .y(y),
        .win_valid(win_valid), .mav(mav), .zcr(zcr),
        .score(score), .state(state), .result_valid(result_valid),
        .mav0(mav0), .zcr0(zcr0), .done(done));

    // tick generator: one pulse every 4 clocks
    reg [1:0] tdiv = 0;
    always @(posedge clk) begin
        tdiv <= tdiv + 1'b1;
        tick <= (tdiv == 2'd3) && !rst;
    end

    reg [23:0] golden [0:NWIN-1];
    integer win = 0, errors = 0;
    integer first_caution = -1, first_fatigue = -1;
    reg [23:0] got;

    initial begin
        $readmemh(`GOLDEN_FILE, golden);
        $dumpfile("tb_emg_core.vcd");
        $dumpvars(0, tb_emg_core);
        repeat (5) @(posedge clk);
        rst = 0;
    end

    always @(posedge clk) begin
        if (result_valid) begin
            got = {mav[7:0], zcr, 1'b0, score, 2'b00, state};
            if (mav[8]) begin
                $display("ERROR window %0d: MAV overflow (%0d)", win, mav);
                errors = errors + 1;
            end
            if (got !== golden[win]) begin
                $display("MISMATCH window %0d: got MAV=%0d ZCR=%0d score=%0d state=%0d | expected %h",
                         win, mav, zcr, score, state, golden[win]);
                errors = errors + 1;
            end
            if (state == 2 && first_caution < 0) first_caution = win;
            if (state == 3 && first_fatigue < 0) first_fatigue = win;
            win = win + 1;
        end
    end

    initial begin : finish_block
        wait (done);
        repeat (50) @(posedge clk);
        $display("--------------------------------------------------");
        $display("windows checked : %0d / %0d", win, NWIN);
        $display("baseline        : MAV0=%0d ZCR0=%0d", mav0, zcr0);
        $display("first CAUTION   : window %0d (%0d.%02d s)", first_caution, (first_caution*64)/100, (first_caution*64)%100);
        $display("first FATIGUE   : window %0d (%0d.%02d s)", first_fatigue, (first_fatigue*64)/100, (first_fatigue*64)%100);
        if (errors == 0 && win == NWIN) $display("RESULT: PASS - RTL matches the golden model on every window");
        else                            $display("RESULT: FAIL - %0d errors", errors);
        $display("--------------------------------------------------");
        $finish;
    end

    initial begin
        #20_000_000;                      // safety timeout
        $display("RESULT: FAIL - timeout");
        $finish;
    end
endmodule
