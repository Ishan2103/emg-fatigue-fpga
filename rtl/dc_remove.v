// dc_remove.v
// Removes the DC offset with a shift-only first-order IIR (no multipliers):
//     y[n]   = x[n] - (m[n] >>> 6)
//     m[n+1] = m[n] + (((x[n] <<< 6) - m[n]) >>> 6)
// m is the running mean kept in Q6 (6 fractional bits) so small changes are not lost.
// Time constant = 64 samples = 0.32 s at 200 Hz -> high-pass corner ~0.5 Hz.
// Matches golden_model.dc_remove() bit for bit (arithmetic shifts round toward -inf, like Python >>).
`timescale 1ns / 1ps
module dc_remove (
    input  wire              clk,
    input  wire              rst,
    input  wire              in_valid,
    input  wire signed [7:0] x,
    output reg               out_valid,
    output reg  signed [9:0] y          // range -256..+255 fits in 10 bits
);
    reg  signed [17:0] m;               // running mean, Q6
    wire signed [17:0] x_q6  = {{4{x[7]}}, x, 6'b0};      // x <<< 6, sign extended to 18 bits
    wire signed [17:0] m_int = m >>> 6;                   // integer part of the mean
    wire signed [17:0] delta = (x_q6 - m) >>> 6;
    wire signed [17:0] y_full = {{10{x[7]}}, x} - m_int;

    always @(posedge clk) begin
        if (rst) begin
            m         <= 18'sd0;
            y         <= 10'sd0;
            out_valid <= 1'b0;
        end else begin
            out_valid <= in_valid;
            if (in_valid) begin
                y <= y_full[9:0];
                m <= m + delta;
            end
        end
    end
endmodule
