// uart_seq.v - byte sequencer for multi-byte values.
//
// uart_tx sends one byte at a time. A window result is five bytes plus a sync byte, so
// something has to hand them over in order and wait for each one to finish. That is this
// module: on 'start' it latches the whole frame, sends byte 0 (data[7:0]) first, and pushes
// the next byte every time uart_tx reports tx_done.
//
// If a new frame is requested while one is still going out, the new frame is ignored and
// 'dropped' latches high. That should never happen in this design (a frame is far shorter
// than a window), and the testbench checks that it stays low.
`timescale 1ns / 1ps
module uart_seq #(
    parameter MAXB = 6                      // maximum bytes per frame
) (
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 start,      // one-cycle request to send a frame
    input  wire [3:0]           nbytes,     // bytes in this frame, 1..MAXB
    input  wire [8*MAXB-1:0]    data,       // byte 0 in the low bits, sent first
    output reg  [7:0]           tx_data,
    output reg                  tx_start,
    input  wire                 tx_busy,
    input  wire                 tx_done,
    output wire                 busy,
    output reg                  dropped     // sticky: a frame was requested while busy
);
    reg [8*MAXB-1:0] hold;
    reg [3:0]        idx, n;
    reg              active;

    // next byte of the frame, selected by a variable shift. Named explicitly and sliced to 8
    // bits so the narrowing is visible in the source rather than an implicit truncation.
    wire [8*MAXB-1:0] shifted   = hold >> (8 * (idx + 4'd1));
    wire [7:0]        next_byte = shifted[7:0];

    assign busy = active;

    always @(posedge clk) begin
        if (rst) begin
            active   <= 1'b0;
            tx_start <= 1'b0;
            tx_data  <= 8'd0;
            idx      <= 4'd0;
            n        <= 4'd0;
            hold     <= {(8*MAXB){1'b0}};
            dropped  <= 1'b0;
        end else begin
            tx_start <= 1'b0;
            if (start) begin
                if (active || tx_busy) begin
                    dropped <= 1'b1;                  // frame lost, flagged for the LEDs
                end else begin
                    hold     <= data;
                    n        <= nbytes;
                    idx      <= 4'd0;
                    tx_data  <= data[7:0];            // first byte
                    tx_start <= 1'b1;
                    active   <= 1'b1;
                end
            end else if (active && tx_done) begin
                if (idx + 4'd1 >= n) begin
                    active <= 1'b0;                   // frame complete
                end else begin
                    idx      <= idx + 4'd1;
                    tx_data  <= next_byte;
                    tx_start <= 1'b1;
                end
            end
        end
    end
endmodule
