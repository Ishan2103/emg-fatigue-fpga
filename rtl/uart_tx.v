// uart_tx.v - UART transmitter: baud-rate generator + transmit FSM (8 data bits, no parity, 1 stop).
//
// Two modules:
//   uart_baud : divides the system clock down to one pulse per bit period.
//   uart_tx   : shifts one byte out on 'tx' as start | d0..d7 | stop.
//
// The line idles high. A byte is sent by holding tx_data and pulsing tx_start for one clock
// while busy is low; tx_done pulses for one clock when the stop bit has finished, which is
// what the byte sequencer uses to push the next byte.
`timescale 1ns / 1ps

// ---------------------------------------------------------------------------
// uart_baud: one 'tick' pulse every CLK_HZ/BAUD clocks while 'en' is high.
// Holding en low keeps the counter cleared, so the first bit period after a
// start is a full period and never a partial one.
// ---------------------------------------------------------------------------
module uart_baud #(
    parameter CLK_HZ = 100_000_000,
    parameter BAUD   = 115_200
) (
    input  wire clk,
    input  wire rst,
    input  wire en,
    output reg  tick
);
    localparam integer DIV = CLK_HZ / BAUD;         // 868 at 100 MHz / 115200
    localparam integer CW  = (DIV < 4) ? 2 : $clog2(DIV);   // counter only as wide as it needs to be

    reg [CW-1:0] cnt;

    always @(posedge clk) begin
        if (rst || !en) begin
            cnt  <= {CW{1'b0}};
            tick <= 1'b0;
        end else if (cnt >= DIV - 1) begin
            cnt  <= {CW{1'b0}};
            tick <= 1'b1;
        end else begin
            cnt  <= cnt + 1'b1;
            tick <= 1'b0;
        end
    end

    // synthesis-time sanity check on the divider
    initial begin
        if (DIV < 2) begin
            $display("uart_baud: CLK_HZ/BAUD = %0d, must be >= 2", DIV);
            $finish;
        end
    end
endmodule

// ---------------------------------------------------------------------------
// uart_tx: 8N1 transmitter.
//   IDLE  - line high, waiting for tx_start
//   START - start bit (low) held for one bit period
//   DATA  - 8 data bits, least-significant bit first
//   STOP  - stop bit (high) held for one bit period, then tx_done pulses
// ---------------------------------------------------------------------------
module uart_tx #(
    parameter CLK_HZ = 100_000_000,
    parameter BAUD   = 115_200
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       tx_start,          // one-cycle request, ignored while busy
    input  wire [7:0] tx_data,           // byte to send, sampled when tx_start is seen
    output reg        tx,                // serial output, idles high
    output wire       busy,
    output reg        tx_done            // one-cycle pulse at the end of the stop bit
);
    localparam [1:0] IDLE  = 2'd0,
                     START = 2'd1,
                     DATA  = 2'd2,
                     STOP  = 2'd3;

    reg  [1:0] st;
    reg  [2:0] bit_i;
    reg  [7:0] sh;

    wire active = (st != IDLE);
    wire btick;

    uart_baud #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) u_baud (
        .clk(clk), .rst(rst), .en(active), .tick(btick));

    assign busy = active;

    always @(posedge clk) begin
        if (rst) begin
            st      <= IDLE;
            tx      <= 1'b1;
            bit_i   <= 3'd0;
            sh      <= 8'd0;
            tx_done <= 1'b0;
        end else begin
            tx_done <= 1'b0;
            case (st)
                IDLE: begin
                    tx <= 1'b1;
                    if (tx_start) begin
                        sh <= tx_data;
                        tx <= 1'b0;               // start bit on the line
                        st <= START;
                    end
                end
                START: if (btick) begin
                    tx    <= sh[0];               // first data bit
                    sh    <= {1'b0, sh[7:1]};
                    bit_i <= 3'd0;
                    st    <= DATA;
                end
                DATA: if (btick) begin
                    if (bit_i == 3'd7) begin
                        tx <= 1'b1;               // stop bit
                        st <= STOP;
                    end else begin
                        tx    <= sh[0];
                        sh    <= {1'b0, sh[7:1]};
                        bit_i <= bit_i + 3'd1;
                    end
                end
                STOP: if (btick) begin
                    tx      <= 1'b1;
                    tx_done <= 1'b1;
                    st      <= IDLE;
                end
                default: st <= IDLE;
            endcase
        end
    end
endmodule
