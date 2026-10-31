// emg_core_axi.v - the EMG fatigue detector as a reusable IP block.
//
// This is the version with real interfaces. The sample memory is NOT part of it: samples
// arrive on an AXI4-Stream slave port, so the same block works with a ROM playing a dataset,
// a live ADC, or a UVM driver. Results leave on an AXI4-Stream master port, and every
// threshold is programmable over AXI4-Lite instead of being baked into the logic.
//
//   s_axis  (8-bit)   samples in,  tlast marks the end of a recording
//   m_axis  (32-bit)  one word per window:
//                        [7:0]   MAV low 8 bits
//                        [15:8]  ZCR
//                        [23:16] status = {2'b00, MAV[8], score[2:0], state[1:0]}
//                        [31:24] window index
//                     which is byte for byte the payload of the UART RESULT frame, so the
//                     reporter can sit straight on this stream.
//   s_axi   (32-bit)  AXI4-Lite control and status, see axi4lite_csr.v for the map
//
// Backpressure is real in both directions. The result stream feeds a 4-deep FIFO, and if a
// consumer stalls long enough to fill it, s_axis_tready drops and the sample producer is
// held off. Nothing is silently discarded. That path is what the UVM environment randomizes.
`timescale 1ns / 1ps
module emg_core_axi #(
    parameter ADDR_W = 6
) (
    input  wire               clk,
    input  wire               rst,                 // active high, synchronous

    // ---------------- AXI4-Stream slave: samples in ----------------
    input  wire signed [7:0]  s_axis_tdata,
    input  wire               s_axis_tvalid,
    output wire               s_axis_tready,
    input  wire               s_axis_tlast,

    // ---------------- AXI4-Stream master: window results out ----------------
    output wire [31:0]        m_axis_tdata,
    output wire               m_axis_tvalid,
    input  wire               m_axis_tready,
    output wire               m_axis_tlast,

    // ---------------- AXI4-Lite slave: control and status ----------------
    input  wire [ADDR_W-1:0]  s_axi_awaddr,
    input  wire [2:0]         s_axi_awprot,
    input  wire               s_axi_awvalid,
    output wire               s_axi_awready,
    input  wire [31:0]        s_axi_wdata,
    input  wire [3:0]         s_axi_wstrb,
    input  wire               s_axi_wvalid,
    output wire               s_axi_wready,
    output wire [1:0]         s_axi_bresp,
    output wire               s_axi_bvalid,
    input  wire               s_axi_bready,
    input  wire [ADDR_W-1:0]  s_axi_araddr,
    input  wire [2:0]         s_axi_arprot,
    input  wire               s_axi_arvalid,
    output wire               s_axi_arready,
    output wire [31:0]        s_axi_rdata,
    output wire [1:0]         s_axi_rresp,
    output wire               s_axi_rvalid,
    input  wire               s_axi_rready,

    output wire               irq
);
    // ---------------- control ----------------
    wire       enable, irq_enable, soft_reset;
    wire [9:0] thr_mav_1, thr_mav_2, thr_mav_3, thr_zcr_1, thr_zcr_2, thr_zcr_3;
    wire [2:0] caution_score, fatigue_score, hold;

    // soft_reset from the CSR clears the datapath but not the registers
    wire dp_rst = rst | soft_reset;

    // ---------------- sample intake ----------------
    wire fifo_full;
    assign s_axis_tready = enable && !fifo_full;

    wire sample_fire = s_axis_tvalid && s_axis_tready;

    // ---------------- processing chain ----------------
    wire signed [9:0] y;
    wire              y_valid, win_valid, result_valid;
    wire [8:0]        mav, mav0;
    wire [7:0]        zcr, zcr0;
    wire [2:0]        score;
    wire [1:0]        state;

    dc_remove u_dc (
        .clk(clk), .rst(dp_rst), .in_valid(sample_fire), .x(s_axis_tdata),
        .out_valid(y_valid), .y(y));

    feature_extract #(.LOG2WIN(7), .DEADBAND(4)) u_feat (
        .clk(clk), .rst(dp_rst), .in_valid(y_valid), .y(y),
        .win_valid(win_valid), .mav(mav), .zcr(zcr));

    fatigue_fsm u_fsm (
        .clk(clk), .rst(dp_rst), .win_valid(win_valid), .mav(mav), .zcr(zcr),
        .thr_mav_1(thr_mav_1), .thr_mav_2(thr_mav_2), .thr_mav_3(thr_mav_3),
        .thr_zcr_1(thr_zcr_1), .thr_zcr_2(thr_zcr_2), .thr_zcr_3(thr_zcr_3),
        .caution_score(caution_score), .fatigue_score(fatigue_score), .hold(hold),
        .score(score), .state(state), .out_valid(result_valid),
        .mav0(mav0), .zcr0(zcr0));

    // ---------------- bookkeeping ----------------
    reg [15:0] win_count;
    reg        done, overflow;
    reg [1:0]  state_d;

    // tlast is accepted together with the final sample; the recording is finished once the
    // window containing it has produced its result
    reg        last_seen;

    always @(posedge clk) begin
        if (rst) begin
            win_count <= 16'd0; done <= 1'b0; overflow <= 1'b0;
            state_d <= 2'd0; last_seen <= 1'b0;
        end else if (soft_reset) begin
            win_count <= 16'd0; done <= 1'b0; overflow <= 1'b0;
            state_d <= 2'd0; last_seen <= 1'b0;
        end else begin
            if (sample_fire && s_axis_tlast) last_seen <= 1'b1;
            if (result_valid) begin
                win_count <= win_count + 16'd1;
                state_d   <= state;
                if (mav[8]) overflow <= 1'b1;        // sticky: MAV exceeded 8 bits
                if (last_seen) done <= 1'b1;
            end
        end
    end

    wire calibrated  = (win_count >= 16'd8);
    wire evt_caution = result_valid && (state == 2'd2) && (state_d != 2'd2);
    wire evt_fatigue = result_valid && (state == 2'd3) && (state_d != 2'd3);
    wire evt_done    = result_valid && last_seen && !done;

    // ---------------- result FIFO -> AXI4-Stream master ----------------
    wire [31:0] result_word = {win_count[7:0],
                               2'b00, mav[8], score, state,
                               zcr,
                               mav[7:0]};

    axis_result_fifo u_fifo (
        .clk(clk), .rst(dp_rst),
        .in_data(result_word), .in_last(evt_done), .in_valid(result_valid),
        .full(fifo_full),
        .out_data(m_axis_tdata), .out_last(m_axis_tlast),
        .out_valid(m_axis_tvalid), .out_ready(m_axis_tready));

    // ---------------- register block ----------------
    axi4lite_csr #(.ADDR_W(ADDR_W)) u_csr (
        .clk(clk), .rst(rst),
        .s_axi_awaddr(s_axi_awaddr), .s_axi_awprot(s_axi_awprot),
        .s_axi_awvalid(s_axi_awvalid), .s_axi_awready(s_axi_awready),
        .s_axi_wdata(s_axi_wdata), .s_axi_wstrb(s_axi_wstrb), .s_axi_wvalid(s_axi_wvalid),
        .s_axi_wready(s_axi_wready),
        .s_axi_bresp(s_axi_bresp), .s_axi_bvalid(s_axi_bvalid), .s_axi_bready(s_axi_bready),
        .s_axi_araddr(s_axi_araddr), .s_axi_arprot(s_axi_arprot),
        .s_axi_arvalid(s_axi_arvalid), .s_axi_arready(s_axi_arready),
        .s_axi_rdata(s_axi_rdata), .s_axi_rresp(s_axi_rresp), .s_axi_rvalid(s_axi_rvalid),
        .s_axi_rready(s_axi_rready),
        .enable(enable), .soft_reset(soft_reset), .irq_enable(irq_enable),
        .thr_mav_1(thr_mav_1), .thr_mav_2(thr_mav_2), .thr_mav_3(thr_mav_3),
        .thr_zcr_1(thr_zcr_1), .thr_zcr_2(thr_zcr_2), .thr_zcr_3(thr_zcr_3),
        .caution_score(caution_score), .fatigue_score(fatigue_score), .hold(hold),
        .state(state), .score(score), .calibrated(calibrated), .done(done),
        .overflow(overflow), .win_count(win_count),
        .mav0(mav0), .zcr0(zcr0), .mav(mav), .zcr(zcr),
        .evt_caution(evt_caution), .evt_fatigue(evt_fatigue), .evt_done(evt_done),
        .irq(irq));
endmodule

// ---------------------------------------------------------------------------
// axis_result_fifo: 4-deep FIFO between the window results and the AXI4-Stream
// master port. 'full' is what makes the sample port apply backpressure, so a
// stalled consumer slows the producer down instead of losing a result.
// ---------------------------------------------------------------------------
module axis_result_fifo #(
    parameter DEPTH_LOG2 = 2                 // 4 entries
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [31:0] in_data,
    input  wire        in_last,
    input  wire        in_valid,
    output wire        full,
    output wire [31:0] out_data,
    output wire        out_last,
    output wire        out_valid,
    input  wire        out_ready
);
    localparam DEPTH = 1 << DEPTH_LOG2;

    reg [32:0] mem [0:DEPTH-1];              // {last, data}
    reg [DEPTH_LOG2:0] wptr, rptr;           // one extra bit to tell full from empty

    wire [DEPTH_LOG2:0] count = wptr - rptr;

    assign full      = (count == DEPTH);
    assign out_valid = (count != 0);
    assign out_data  = mem[rptr[DEPTH_LOG2-1:0]][31:0];
    assign out_last  = mem[rptr[DEPTH_LOG2-1:0]][32];

    always @(posedge clk) begin
        if (rst) begin
            wptr <= 0;
            rptr <= 0;
        end else begin
            if (in_valid && !full) begin
                mem[wptr[DEPTH_LOG2-1:0]] <= {in_last, in_data};
                wptr <= wptr + 1'b1;
            end
            if (out_valid && out_ready)
                rptr <= rptr + 1'b1;
        end
    end
endmodule
