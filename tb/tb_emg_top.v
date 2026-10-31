// tb_emg_top.v - smoke test of the full board design (tick, debounce, LEDs, 7-seg, buzzer).
// Uses a tiny CLK_HZ so a whole recording plays in a short simulation, and checks that
// the LEDs end in the FATIGUE state, the buzzer toggles, and the reset button restarts.
`timescale 1ns / 1ps
`ifndef ROM_FILE
  `define ROM_FILE "emg_ch5.hex"
`endif
module tb_emg_top;
    reg clk = 0;
    always #5 clk = ~clk;

    reg        btn = 1;                   // push buttons are active-low: 1 = released, 0 = pressed
    reg [15:0] sw  = 16'h0003;            // x10 speed, buzzer not muted
    wire [15:0] led;
    wire [6:0]  seg;
    wire [3:0]  an;
    wire        dp;
    wire        buzz;
    wire        uart_tx_pin;

    // CLK_HZ = 40000 -> at x10 a sample every 20 clocks; buzzer tone 10 Hz; 1 s = 40000 clocks
    // UART_BAUD is scaled with the clock (40000/4000 = 10 clocks per bit) so a 6-byte frame
    // still fits inside one window at this compressed time scale.
    emg_top #(.CLK_HZ(40_000), .DEBOUNCE_N(4), .UART_BAUD(4_000), .INIT_FILE(`ROM_FILE)) dut (
        .clk(clk), .btn_rst(btn), .sw(sw), .led(led), .seg(seg), .an(an), .dp(dp), .buzzer_out(buzz),
        .uart_tx_pin(uart_tx_pin));

    integer buzz_edges = 0;
    reg buzz_d = 0;
    always @(posedge clk) begin buzz_d <= buzz; if (buzz & ~buzz_d) buzz_edges = buzz_edges + 1; end

    integer uart_edges = 0;
    reg uart_d = 1;
    always @(posedge clk) begin uart_d <= uart_tx_pin; if (~uart_tx_pin & uart_d) uart_edges = uart_edges + 1; end

    integer ok = 1;
    initial begin
        wait (led[11]);                   // recording finished
        repeat (100) @(posedge clk);
        $display("end of recording: led=%b (bit15 FATIGUE=%b, bit14 CAUTION=%b), score bar=%b",
                 led, led[15], led[14], led[5:0]);
        if (!led[15]) begin $display("expected FATIGUE LED on"); ok = 0; end
        if (buzz_edges == 0) begin $display("expected buzzer activity"); ok = 0; end
        if (uart_edges == 0) begin $display("expected UART activity on uart_tx_pin"); ok = 0; end
        if (led[7])          begin $display("UART reported a dropped frame"); ok = 0; end
        // press reset
        btn = 0; repeat (20) @(posedge clk); btn = 1; repeat (20) @(posedge clk);
        if (!led[12] || led[15] || led[11]) begin $display("reset did not restart calibration"); ok = 0; end
        $display("buzzer rising edges seen: %0d", buzz_edges);
        $display("UART falling edges seen : %0d (start bits plus 1->0 data transitions)", uart_edges);
        if (ok) $display("TOP SMOKE TEST: PASS");
        else    $display("TOP SMOKE TEST: FAIL");
        $finish;
    end
    initial begin #50_000_000; $display("TOP SMOKE TEST: FAIL - timeout"); $finish; end
endmodule
