// axis_rom_source.v - the stored recording as an AXI4-Stream master.
//
// The ROM used to live inside the processing core, which meant the "system" could only ever
// analyse one subject's one channel. Now it is a stream source that sits outside the IP, so
// emg_core_axi sees nothing but an AXI4-Stream port and a live ADC front-end could replace
// this block without touching the detector.
//
// A sample is fetched on every 'tick' and held in a one-deep skid register until the consumer
// takes it. If a tick arrives while the previous sample is still waiting, that is a genuine
// real-time overrun (the consumer is slower than the sample rate), so 'overrun' latches high
// rather than the sample being quietly dropped.
`timescale 1ns / 1ps
module axis_rom_source #(
    parameter DEPTH = 24064
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               tick,              // one pulse per sample period

    output wire signed [7:0]  m_axis_tdata,
    output wire               m_axis_tvalid,
    input  wire               m_axis_tready,
    output wire               m_axis_tlast,

    output reg                overrun,           // sticky: consumer could not keep up
    output reg                delivered_last      // the final sample has been accepted
);
    reg               pending;
    reg signed [7:0]  data_r;
    reg               last_r;

    // fetch when the skid slot is free, or is being freed this very cycle
    wire slot_free = !pending || m_axis_tready;
    wire rom_tick  = tick && slot_free;

    wire signed [7:0] rom_sample;
    wire              rom_valid, rom_done;

    emg_rom_player #(.DEPTH(DEPTH)) u_rom (
        .clk(clk), .rst(rst), .tick(rom_tick),
        .sample(rom_sample), .sample_valid(rom_valid), .done(rom_done));

    assign m_axis_tdata  = data_r;
    assign m_axis_tvalid = pending;
    assign m_axis_tlast  = last_r;

    wire accept = pending && m_axis_tready;

    always @(posedge clk) begin
        if (rst) begin
            pending <= 1'b0; data_r <= 8'sd0; last_r <= 1'b0;
            overrun <= 1'b0; delivered_last <= 1'b0;
        end else begin
            // a tick that cannot be served is an overrun
            if (tick && !slot_free) overrun <= 1'b1;

            if (accept && last_r) delivered_last <= 1'b1;

            // the set must win over the clear, or a sample landing in the same cycle as an
            // accept would be lost
            if (rom_valid) begin
                data_r  <= rom_sample;
                last_r  <= rom_done;             // rom_done rises with the final sample
                pending <= 1'b1;
            end else if (accept) begin
                pending <= 1'b0;
            end
        end
    end
endmodule
