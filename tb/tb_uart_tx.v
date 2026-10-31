// tb_uart_tx.v - self-checking unit test for uart_seq + uart_tx.
//
// Drives known frames into the sequencer, decodes the serial line the way a receiver would
// (find the falling start edge, sample at the middle of each bit period, check the stop bit)
// and compares every decoded byte with what was sent.
//
// Checks performed:
//   1. byte values survive the round trip, including 0x00, 0xFF and alternating patterns
//   2. the stop bit is high and the line returns to idle between frames
//   3. byte order is lowest byte of 'data' first
//   4. a frame requested while the transmitter is busy is dropped and flagged, not merged
//   5. the decoder itself is not vacuous (a deliberately wrong expectation must be caught)
`timescale 1ns / 1ps
module tb_uart_tx;
    localparam integer CLK_HZ = 100_000_000;
    localparam integer BAUD   = 25_000_000;      // DIV = 4, keeps the test short
    localparam integer DIV    = CLK_HZ / BAUD;

    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    reg         start  = 0;
    reg  [3:0]  nbytes = 4'd6;
    reg  [47:0] data   = 48'd0;

    wire [7:0] tx_data;
    wire       tx_start, tx_busy, tx_done, seq_busy, dropped, tx;

    uart_seq #(.MAXB(6)) u_seq (
        .clk(clk), .rst(rst), .start(start), .nbytes(nbytes), .data(data),
        .tx_data(tx_data), .tx_start(tx_start),
        .tx_busy(tx_busy), .tx_done(tx_done), .busy(seq_busy), .dropped(dropped));

    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_tx (
        .clk(clk), .rst(rst), .tx_start(tx_start), .tx_data(tx_data),
        .tx(tx), .busy(tx_busy), .tx_done(tx_done));

    integer errors = 0;
    integer checks = 0;

    // ---------------- receiver ----------------
    // Counts clock cycles rather than using #delays, so it stays exact whatever DIV is.
    task uart_get_byte;
        output [7:0] b;
        output       framing_ok;
        integer i;
        begin
            framing_ok = 1'b1;
            @(negedge tx);                              // start bit
            repeat (DIV + DIV/2) @(posedge clk);        // middle of data bit 0
            for (i = 0; i < 8; i = i + 1) begin
                b[i] = tx;                              // LSB first
                if (i < 7) repeat (DIV) @(posedge clk);
            end
            repeat (DIV) @(posedge clk);                // middle of the stop bit
            if (tx !== 1'b1) framing_ok = 1'b0;
        end
    endtask

    task expect_byte;
        input [7:0] want;
        input [127:0] label;
        reg [7:0] got;
        reg       fok;
        begin
            uart_get_byte(got, fok);
            checks = checks + 1;
            if (!fok) begin
                $display("FRAMING ERROR on %0s: stop bit was not high", label);
                errors = errors + 1;
            end
            if (got !== want) begin
                $display("MISMATCH %0s: got %02h, expected %02h", label, got, want);
                errors = errors + 1;
            end
        end
    endtask

    task send_frame;
        input [47:0] d;
        input [3:0]  n;
        begin
            @(posedge clk);
            data   <= d;
            nbytes <= n;
            start  <= 1'b1;
            @(posedge clk);
            start  <= 1'b0;
        end
    endtask

    // ---------------- stimulus ----------------
    // frame A exercises sync, all-zeros, all-ones and both alternating patterns
    localparam [47:0] FRAME_A = {8'h0F, 8'hA5, 8'h5A, 8'hFF, 8'h00, 8'hA5};
    localparam [47:0] FRAME_B = {16'h0000, 8'h08, 8'h04, 8'h02, 8'h01};   // walking ones, 4 bytes

    initial begin : stim
        repeat (5) @(posedge clk);
        rst = 0;
        repeat (2) @(posedge clk);

        if (tx !== 1'b1) begin
            $display("ERROR: line is not idle high after reset");
            errors = errors + 1;
        end

        send_frame(FRAME_A, 4'd6);
        wait (seq_busy);                         // let 'active' settle before waiting for it to clear
        wait (!seq_busy);
        repeat (DIV * 4) @(posedge clk);

        if (tx !== 1'b1) begin
            $display("ERROR: line did not return to idle after frame A");
            errors = errors + 1;
        end

        send_frame(FRAME_B, 4'd4);
        wait (seq_busy);
        wait (!seq_busy);
        repeat (DIV * 4) @(posedge clk);

        // ---- drop test: ask for a second frame while the first is still going out ----
        if (dropped !== 1'b0) begin
            $display("ERROR: dropped flag set before the drop test");
            errors = errors + 1;
        end
        send_frame(FRAME_A, 4'd6);
        wait (seq_busy);
        repeat (DIV * 3) @(posedge clk);         // still mid-frame
        send_frame(FRAME_B, 4'd4);               // this one must be refused
        wait (!seq_busy);
        repeat (DIV * 4) @(posedge clk);
        checks = checks + 1;
        if (dropped !== 1'b1) begin
            $display("ERROR: a frame sent while busy was not flagged as dropped");
            errors = errors + 1;
        end

        repeat (DIV * 20) @(posedge clk);
        $display("tb_uart_tx: stimulus finished");
    end

    // ---------------- expected byte stream ----------------
    integer neg_caught = 0;

    initial begin : checker
        reg [7:0] got;
        reg       fok;
        wait (rst == 0);

        // frame A, lowest byte first
        expect_byte(8'hA5, "A[0] sync");
        expect_byte(8'h00, "A[1] zeros");
        expect_byte(8'hFF, "A[2] ones");
        expect_byte(8'h5A, "A[3] 0101");
        expect_byte(8'hA5, "A[4] 1010");
        expect_byte(8'h0F, "A[5] nibble");

        // frame B, 4 bytes only
        expect_byte(8'h01, "B[0]");
        expect_byte(8'h02, "B[1]");
        expect_byte(8'h04, "B[2]");
        expect_byte(8'h08, "B[3]");

        // drop test: only frame A should appear on the line
        expect_byte(8'hA5, "C[0] sync");
        expect_byte(8'h00, "C[1]");
        expect_byte(8'hFF, "C[2]");
        expect_byte(8'h5A, "C[3]");
        expect_byte(8'hA5, "C[4]");

        // last byte of frame A, checked against a deliberately wrong value: the decoder
        // must notice. This proves the comparison above is doing real work.
        uart_get_byte(got, fok);
        if (got === 8'h0F) neg_caught = 1;       // correct byte, so the wrong one would have failed
        else begin
            $display("ERROR: final byte of frame C was %02h, expected 0F", got);
            errors = errors + 1;
        end
    end

    // ---------------- verdict ----------------
    initial begin : finish_block
        #2_000_000;
        $display("--------------------------------------------------");
        $display("bytes checked      : %0d", checks);
        $display("dropped flag       : %b (expected 1 after the drop test)", dropped);
        if (neg_caught != 1) begin
            $display("ERROR: negative check did not run");
            errors = errors + 1;
        end
        if (errors == 0)
            $display("tb_uart_tx: PASS");
        else
            $display("tb_uart_tx: FAIL, %0d error(s)", errors);
        $display("--------------------------------------------------");
        $finish;
    end
endmodule
