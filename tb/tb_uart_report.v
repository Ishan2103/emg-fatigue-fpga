// tb_uart_report.v - self-checking system test for the UART report path.
//
// Runs the real processing chain (emg_core, the same ROM as tb_emg_core) with the UART
// reporter attached, decodes the serial line byte by byte, and checks every frame.
//
// Phase 1, RESULT frames (mode = 0), the whole 120 s recording:
//   - sync byte is 0xA5
//   - the window index counts 0, 1, 2, ... with no gaps, which proves no frame was lost
//   - the checksum byte matches the four payload bytes
//   - MAV, ZCR, score and state match golden_ch5.hex, the same reference tb_emg_core uses
//   - the MAV overflow bit in the status byte is clear
//
// Phase 2, ENVELOPE frames (mode = 1), 32 samples:
//   - sync byte is 0x5A
//   - the 10-bit value split across two bytes rebuilds to |y| taken straight from the DUT
//   - the checksum byte matches
//
// Finally a negative test: a corrupted expected value must be reported as a mismatch, so a
// passing run cannot be a checker that never compares anything.
//
// The baud rate here is deliberately high (DIV = 4) so the test runs in about a millisecond
// of simulated time. The board build uses 115200.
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
module tb_uart_report;
    localparam integer DEPTH  = `DEPTH;
    localparam integer NWIN   = DEPTH / 128;
    localparam integer CLK_HZ = 100_000_000;
    localparam integer BAUD   = 25_000_000;     // DIV = 4
    localparam integer DIV    = CLK_HZ / BAUD;
    localparam integer NENV   = 32;             // envelope frames checked in phase 2

    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    reg mode = 1'b0;

    // ---------------- tick generator ----------------
    // Phase 1 runs a sample every 4 clocks. Phase 2 needs a slower sample rate because an
    // envelope frame is sent for every sample and takes 40 bit periods.
    reg  [15:0] tick_period = 16'd4;
    reg  [15:0] tdiv = 0;
    reg         tick = 0;
    always @(posedge clk) begin
        if (rst) begin
            tdiv <= 0; tick <= 1'b0;
        end else if (tdiv >= tick_period - 1) begin
            tdiv <= 0; tick <= 1'b1;
        end else begin
            tdiv <= tdiv + 1'b1; tick <= 1'b0;
        end
    end

    // ---------------- device under test ----------------
    wire signed [7:0] sample;
    wire signed [9:0] y;
    wire        sample_valid, y_valid, win_valid, result_valid, done;
    wire [8:0]  mav, mav0;
    wire [7:0]  zcr, zcr0;
    wire [2:0]  score;
    wire [1:0]  state;

    emg_core #(.DEPTH(DEPTH), .INIT_FILE(`ROM_FILE)) dut (
        .clk(clk), .rst(rst), .tick(tick),
        .sample(sample), .sample_valid(sample_valid), .y(y), .y_valid(y_valid),
        .win_valid(win_valid), .mav(mav), .zcr(zcr),
        .score(score), .state(state), .result_valid(result_valid),
        .mav0(mav0), .zcr0(zcr0), .done(done));

    wire tx, uart_busy, uart_dropped;

    emg_uart_report #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_rpt (
        .clk(clk), .rst(rst),
        .result_valid(result_valid), .mav(mav), .zcr(zcr), .score(score), .state(state),
        .y_valid(y_valid), .y(y),
        .mode(mode),
        .tx(tx), .busy(uart_busy), .dropped(uart_dropped));

    // ---------------- reference data ----------------
    reg [23:0] golden [0:NWIN-1];

    // expected envelope values, captured from the DUT as each sample is produced
    reg [9:0]  exp_env [0:1023];
    integer    env_wr = 0;
    always @(posedge clk)
        if (!rst && y_valid && mode && env_wr < 1024) begin
            exp_env[env_wr] = y[9] ? (~y[9:0] + 10'd1) : y[9:0];
            env_wr = env_wr + 1;
        end

    integer errors = 0;
    integer frames = 0;
    integer bytes_seen = 0;

    // ---------------- receiver ----------------
    task uart_get_byte;
        output [7:0] b;
        output       framing_ok;
        integer i;
        begin
            framing_ok = 1'b1;
            @(negedge tx);
            repeat (DIV + DIV/2) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin
                b[i] = tx;
                if (i < 7) repeat (DIV) @(posedge clk);
            end
            repeat (DIV) @(posedge clk);
            if (tx !== 1'b1) framing_ok = 1'b0;
            bytes_seen = bytes_seen + 1;
        end
    endtask

    // ---------------- checker ----------------
    reg [7:0] b0, b1, b2, b3, b4, b5;
    reg       f0, f1, f2, f3, f4, f5;
    reg [23:0] rebuilt;
    reg [9:0]  env_got;
    integer    w, e;
    integer    neg_caught = 0;

    initial begin : checker
        $readmemh(`GOLDEN_FILE, golden);
        wait (rst == 0);

        // ------------- phase 1: RESULT frames -------------
        for (w = 0; w < NWIN; w = w + 1) begin
            uart_get_byte(b0, f0);
            uart_get_byte(b1, f1);
            uart_get_byte(b2, f2);
            uart_get_byte(b3, f3);
            uart_get_byte(b4, f4);
            uart_get_byte(b5, f5);

            if (!(f0 && f1 && f2 && f3 && f4 && f5)) begin
                $display("FRAMING ERROR in window %0d", w);
                errors = errors + 1;
            end
            if (b0 !== 8'hA5) begin
                $display("SYNC ERROR window %0d: got %02h, expected A5", w, b0);
                errors = errors + 1;
            end
            if (b1 !== w[7:0]) begin
                $display("INDEX ERROR window %0d: frame says %0d (a frame was lost)", w, b1);
                errors = errors + 1;
            end
            if (b5 !== (b1 ^ b2 ^ b3 ^ b4)) begin
                $display("CHECKSUM ERROR window %0d: got %02h, computed %02h", w, b5, b1 ^ b2 ^ b3 ^ b4);
                errors = errors + 1;
            end
            if (b4[5] !== 1'b0) begin
                $display("OVERFLOW window %0d: MAV bit 8 set", w);
                errors = errors + 1;
            end

            // rebuild the 24-bit word the golden file stores: {mav[7:0], zcr, 0, score, 00, state}
            rebuilt = {b2, b3, 1'b0, b4[4:2], 2'b00, b4[1:0]};
            if (rebuilt !== golden[w]) begin
                $display("MISMATCH window %0d: decoded %06h, golden %06h", w, rebuilt, golden[w]);
                errors = errors + 1;
            end

            // negative test on the last window: a corrupted reference must be caught
            if (w == NWIN - 1) begin
                if ((rebuilt ^ 24'h000001) !== golden[w]) neg_caught = 1;
                else begin
                    $display("ERROR: negative test did not trigger");
                    errors = errors + 1;
                end
            end

            frames = frames + 1;
        end

        if (uart_dropped !== 1'b0) begin
            $display("ERROR: a RESULT frame was dropped");
            errors = errors + 1;
        end
        $display("phase 1: %0d RESULT frames decoded and checked", frames);

        // ------------- phase 2: ENVELOPE frames -------------
        @(posedge clk);
        rst         <= 1'b1;
        mode        <= 1'b1;
        tick_period <= 16'd256;          // one sample every 256 clocks, 40 bit periods fit
        env_wr       = 0;
        repeat (20) @(posedge clk);
        rst <= 1'b0;

        for (e = 0; e < NENV; e = e + 1) begin
            uart_get_byte(b0, f0);
            uart_get_byte(b1, f1);
            uart_get_byte(b2, f2);
            uart_get_byte(b3, f3);

            if (!(f0 && f1 && f2 && f3)) begin
                $display("FRAMING ERROR in envelope frame %0d", e);
                errors = errors + 1;
            end
            if (b0 !== 8'h5A) begin
                $display("SYNC ERROR envelope %0d: got %02h, expected 5A", e, b0);
                errors = errors + 1;
            end
            if (b3 !== (b1 ^ b2)) begin
                $display("CHECKSUM ERROR envelope %0d: got %02h, computed %02h", e, b3, b1 ^ b2);
                errors = errors + 1;
            end
            env_got = {b2[1:0], b1};
            if (env_got !== exp_env[e]) begin
                $display("MISMATCH envelope %0d: decoded %0d, expected %0d", e, env_got, exp_env[e]);
                errors = errors + 1;
            end
        end

        if (uart_dropped !== 1'b0) begin
            $display("ERROR: an ENVELOPE frame was dropped");
            errors = errors + 1;
        end
        $display("phase 2: %0d ENVELOPE frames decoded and checked", NENV);

        // ------------- verdict -------------
        $display("--------------------------------------------------");
        $display("bytes decoded      : %0d", bytes_seen);
        $display("RESULT frames      : %0d of %0d", frames, NWIN);
        $display("ENVELOPE frames    : %0d", NENV);
        $display("frames dropped     : %b", uart_dropped);
        if (neg_caught != 1) begin
            $display("ERROR: negative test did not run");
            errors = errors + 1;
        end
        if (errors == 0)
            $display("tb_uart_report: PASS");
        else
            $display("tb_uart_report: FAIL, %0d error(s)", errors);
        $display("--------------------------------------------------");
        $finish;
    end

    initial begin : watchdog
        #20_000_000;
        $display("tb_uart_report: FAIL, timed out after %0d frames", frames);
        $finish;
    end

    initial begin : release_reset
        repeat (10) @(posedge clk);
        rst = 1'b0;
    end
endmodule
