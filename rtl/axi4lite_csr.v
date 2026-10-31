// axi4lite_csr.v - AXI4-Lite slave holding the control and status registers for the EMG IP.
//
// Protocol notes (these are the rules the UVM protocol checker asserts):
//   - the write address and write data channels are independent; AW may arrive before W,
//     after W, or in the same cycle, so each is accepted into its own holding register
//   - a response is only issued once BOTH halves of a write have been accepted
//   - *VALID is never allowed to drop before the matching *READY (no handshake withdrawal)
//   - BVALID / RVALID stay asserted until the master accepts them with BREADY / RREADY
//   - an address outside the register map returns SLVERR, not OKAY
//   - WSTRB is honoured per byte lane
//
// Register map, 32-bit registers on 4-byte boundaries:
//   0x00 CTRL       RW   [0] enable  [1] soft_reset (self-clearing)  [2] irq_enable
//   0x04 STATUS     RO   [1:0] state  [4:2] score  [5] calibrated  [6] done  [7] overflow
//   0x08 WIN_COUNT  RO   windows processed since reset
//   0x0C BASELINE   RO   [8:0] MAV0   [23:16] ZCR0
//   0x10 LAST_FEAT  RO   [8:0] MAV    [23:16] ZCR
//   0x14 THR_MAV_1  RW   Q8 numerator, default 288  (x9/8)
//   0x18 THR_MAV_2  RW   Q8 numerator, default 320  (x5/4)
//   0x1C THR_MAV_3  RW   Q8 numerator, default 352  (x11/8)
//   0x20 THR_ZCR_1  RW   Q8 numerator, default 240  (x15/16)
//   0x24 THR_ZCR_2  RW   Q8 numerator, default 224  (x7/8)
//   0x28 THR_ZCR_3  RW   Q8 numerator, default 208  (x13/16)
//   0x2C SCORE_LVL  RW   [2:0] caution_score = 3   [6:4] fatigue_score = 4
//   0x30 HOLD       RW   [2:0] consecutive windows required, default 4
//   0x34 IRQ        W1C  [0] caution reached  [1] fatigue reached  [2] stream done
//   0x38 ID         RO   0x454D4701, "EMG" and version 1
`timescale 1ns / 1ps
module axi4lite_csr #(
    parameter ADDR_W = 6                          // 16 registers
) (
    input  wire               clk,
    input  wire               rst,                // active high, synchronous

    // ---------------- AXI4-Lite slave ----------------
    input  wire [ADDR_W-1:0]  s_axi_awaddr,
    input  wire [2:0]         s_axi_awprot,       // accepted and ignored, as a slave may
    input  wire               s_axi_awvalid,
    output wire               s_axi_awready,
    input  wire [31:0]        s_axi_wdata,
    input  wire [3:0]         s_axi_wstrb,
    input  wire               s_axi_wvalid,
    output wire               s_axi_wready,
    output reg  [1:0]         s_axi_bresp,
    output reg                s_axi_bvalid,
    input  wire               s_axi_bready,
    input  wire [ADDR_W-1:0]  s_axi_araddr,
    input  wire [2:0]         s_axi_arprot,       // accepted and ignored
    input  wire               s_axi_arvalid,
    output wire               s_axi_arready,
    output reg  [31:0]        s_axi_rdata,
    output reg  [1:0]         s_axi_rresp,
    output reg                s_axi_rvalid,
    input  wire               s_axi_rready,

    // ---------------- to the datapath ----------------
    output wire               enable,
    output reg                soft_reset,         // one-cycle pulse
    output wire               irq_enable,
    output wire [9:0]         thr_mav_1,
    output wire [9:0]         thr_mav_2,
    output wire [9:0]         thr_mav_3,
    output wire [9:0]         thr_zcr_1,
    output wire [9:0]         thr_zcr_2,
    output wire [9:0]         thr_zcr_3,
    output wire [2:0]         caution_score,
    output wire [2:0]         fatigue_score,
    output wire [2:0]         hold,

    // ---------------- from the datapath ----------------
    input  wire [1:0]         state,
    input  wire [2:0]         score,
    input  wire               calibrated,
    input  wire               done,
    input  wire               overflow,
    input  wire [15:0]        win_count,
    input  wire [8:0]         mav0,
    input  wire [7:0]         zcr0,
    input  wire [8:0]         mav,
    input  wire [7:0]         zcr,
    input  wire               evt_caution,        // one-cycle pulse on entering CAUTION
    input  wire               evt_fatigue,        // one-cycle pulse on entering FATIGUE
    input  wire               evt_done,
    output wire               irq
);
    localparam [1:0] RESP_OKAY   = 2'b00,
                     RESP_SLVERR = 2'b10;

    // register offsets, as word indices (address >> 2)
    localparam A_CTRL      = 4'h0, A_STATUS    = 4'h1, A_WIN_COUNT = 4'h2, A_BASELINE = 4'h3,
               A_LAST_FEAT = 4'h4, A_THR_MAV_1 = 4'h5, A_THR_MAV_2 = 4'h6, A_THR_MAV_3 = 4'h7,
               A_THR_ZCR_1 = 4'h8, A_THR_ZCR_2 = 4'h9, A_THR_ZCR_3 = 4'hA, A_SCORE_LVL = 4'hB,
               A_HOLD      = 4'hC, A_IRQ       = 4'hD, A_ID        = 4'hE;

    localparam [31:0] ID_VALUE = 32'h454D_4701;

    // ---------------- registers ----------------
    reg        r_enable, r_irq_enable;
    reg [9:0]  r_thr_mav_1, r_thr_mav_2, r_thr_mav_3;
    reg [9:0]  r_thr_zcr_1, r_thr_zcr_2, r_thr_zcr_3;
    reg [2:0]  r_caution_score, r_fatigue_score, r_hold;
    reg [2:0]  r_irq_status;

    assign enable        = r_enable;
    assign irq_enable    = r_irq_enable;
    assign thr_mav_1     = r_thr_mav_1;
    assign thr_mav_2     = r_thr_mav_2;
    assign thr_mav_3     = r_thr_mav_3;
    assign thr_zcr_1     = r_thr_zcr_1;
    assign thr_zcr_2     = r_thr_zcr_2;
    assign thr_zcr_3     = r_thr_zcr_3;
    assign caution_score = r_caution_score;
    assign fatigue_score = r_fatigue_score;
    assign hold          = r_hold;
    assign irq           = r_irq_enable && (r_irq_status != 3'b000);

    // ---------------- write channel ----------------
    // AW and W are latched independently, so any arrival order works.
    reg                aw_held, w_held;
    reg [ADDR_W-1:0]   aw_addr;
    reg [31:0]         w_data;
    reg [3:0]          w_strb;

    // accept while nothing is held and no response is pending
    assign s_axi_awready = !aw_held && !s_axi_bvalid;
    assign s_axi_wready  = !w_held  && !s_axi_bvalid;

    wire aw_now = s_axi_awvalid && s_axi_awready;
    wire w_now  = s_axi_wvalid  && s_axi_wready;

    wire write_ready = (aw_held || aw_now) && (w_held || w_now);
    wire [ADDR_W-1:0] write_addr = aw_held ? aw_addr : s_axi_awaddr;
    wire [31:0]       write_data = w_held  ? w_data  : s_axi_wdata;
    wire [3:0]        write_strb = w_held  ? w_strb  : s_axi_wstrb;
    wire [3:0]        write_idx  = write_addr[5:2];

    // byte-lane merge for the low 16 bits, which is all any writable field needs
    function [31:0] merge;
        input [31:0] old_val;
        input [31:0] new_val;
        input [3:0]  strb;
        begin
            merge = {strb[3] ? new_val[31:24] : old_val[31:24],
                     strb[2] ? new_val[23:16] : old_val[23:16],
                     strb[1] ? new_val[15:8]  : old_val[15:8],
                     strb[0] ? new_val[7:0]   : old_val[7:0]};
        end
    endfunction

    wire [31:0] merged_ctrl      = merge({29'b0, r_irq_enable, 1'b0, r_enable}, write_data, write_strb);
    wire [31:0] merged_thr_mav_1 = merge({22'b0, r_thr_mav_1}, write_data, write_strb);
    wire [31:0] merged_thr_mav_2 = merge({22'b0, r_thr_mav_2}, write_data, write_strb);
    wire [31:0] merged_thr_mav_3 = merge({22'b0, r_thr_mav_3}, write_data, write_strb);
    wire [31:0] merged_thr_zcr_1 = merge({22'b0, r_thr_zcr_1}, write_data, write_strb);
    wire [31:0] merged_thr_zcr_2 = merge({22'b0, r_thr_zcr_2}, write_data, write_strb);
    wire [31:0] merged_thr_zcr_3 = merge({22'b0, r_thr_zcr_3}, write_data, write_strb);
    wire [31:0] merged_score_lvl = merge({25'b0, r_fatigue_score, 1'b0, r_caution_score},
                                         write_data, write_strb);
    wire [31:0] merged_hold      = merge({29'b0, r_hold}, write_data, write_strb);

    // is this a writable register?
    wire write_hit = (write_idx == A_CTRL)      || (write_idx == A_THR_MAV_1) ||
                     (write_idx == A_THR_MAV_2) || (write_idx == A_THR_MAV_3) ||
                     (write_idx == A_THR_ZCR_1) || (write_idx == A_THR_ZCR_2) ||
                     (write_idx == A_THR_ZCR_3) || (write_idx == A_SCORE_LVL) ||
                     (write_idx == A_HOLD)      || (write_idx == A_IRQ);

    always @(posedge clk) begin
        if (rst) begin
            aw_held <= 1'b0; w_held <= 1'b0;
            aw_addr <= {ADDR_W{1'b0}}; w_data <= 32'b0; w_strb <= 4'b0;
            s_axi_bvalid <= 1'b0; s_axi_bresp <= RESP_OKAY;
            soft_reset <= 1'b0;
            r_enable <= 1'b0; r_irq_enable <= 1'b0;
            r_thr_mav_1 <= 10'd288; r_thr_mav_2 <= 10'd320; r_thr_mav_3 <= 10'd352;
            r_thr_zcr_1 <= 10'd240; r_thr_zcr_2 <= 10'd224; r_thr_zcr_3 <= 10'd208;
            r_caution_score <= 3'd3; r_fatigue_score <= 3'd4; r_hold <= 3'd4;
            r_irq_status <= 3'b000;
        end else begin
            soft_reset <= 1'b0;                 // one cycle only

            // latch whichever half arrived first
            if (aw_now && !write_ready) begin aw_held <= 1'b1; aw_addr <= s_axi_awaddr; end
            if (w_now  && !write_ready) begin w_held  <= 1'b1; w_data  <= s_axi_wdata;
                                              w_strb  <= s_axi_wstrb; end

            // ---- commit a write ----
            if (write_ready && !s_axi_bvalid) begin
                aw_held <= 1'b0;
                w_held  <= 1'b0;
                s_axi_bvalid <= 1'b1;
                s_axi_bresp  <= write_hit ? RESP_OKAY : RESP_SLVERR;

                case (write_idx)
                    A_CTRL: begin
                        r_enable     <= merged_ctrl[0];
                        soft_reset   <= merged_ctrl[1];     // self-clearing
                        r_irq_enable <= merged_ctrl[2];
                    end
                    A_THR_MAV_1: r_thr_mav_1 <= merged_thr_mav_1[9:0];
                    A_THR_MAV_2: r_thr_mav_2 <= merged_thr_mav_2[9:0];
                    A_THR_MAV_3: r_thr_mav_3 <= merged_thr_mav_3[9:0];
                    A_THR_ZCR_1: r_thr_zcr_1 <= merged_thr_zcr_1[9:0];
                    A_THR_ZCR_2: r_thr_zcr_2 <= merged_thr_zcr_2[9:0];
                    A_THR_ZCR_3: r_thr_zcr_3 <= merged_thr_zcr_3[9:0];
                    A_SCORE_LVL: begin
                        r_caution_score <= merged_score_lvl[2:0];
                        r_fatigue_score <= merged_score_lvl[6:4];
                    end
                    A_HOLD: r_hold <= merged_hold[2:0];
                    A_IRQ:  r_irq_status <= r_irq_status & ~write_data[2:0];   // write 1 to clear
                    default: ;                              // unmapped: SLVERR, no state change
                endcase
            end else if (s_axi_bvalid && s_axi_bready) begin
                s_axi_bvalid <= 1'b0;
            end

            // ---- event capture, after the W1C so a clear in the same cycle does not lose an event ----
            if (evt_caution) r_irq_status[0] <= 1'b1;
            if (evt_fatigue) r_irq_status[1] <= 1'b1;
            if (evt_done)    r_irq_status[2] <= 1'b1;
        end
    end

    // ---------------- read channel ----------------
    assign s_axi_arready = !s_axi_rvalid;

    wire       ar_now   = s_axi_arvalid && s_axi_arready;
    wire [3:0] read_idx = s_axi_araddr[5:2];

    reg [31:0] read_data;
    reg        read_hit;

    always @(*) begin
        read_hit  = 1'b1;
        case (read_idx)
            A_CTRL:      read_data = {29'b0, r_irq_enable, 1'b0, r_enable};
            A_STATUS:    read_data = {24'b0, overflow, done, calibrated, score, state};
            A_WIN_COUNT: read_data = {16'b0, win_count};
            A_BASELINE:  read_data = {8'b0, zcr0, 7'b0, mav0};   // ZCR0 at [23:16], MAV0 at [8:0]
            A_LAST_FEAT: read_data = {8'b0, zcr, 7'b0, mav};
            A_THR_MAV_1: read_data = {22'b0, r_thr_mav_1};
            A_THR_MAV_2: read_data = {22'b0, r_thr_mav_2};
            A_THR_MAV_3: read_data = {22'b0, r_thr_mav_3};
            A_THR_ZCR_1: read_data = {22'b0, r_thr_zcr_1};
            A_THR_ZCR_2: read_data = {22'b0, r_thr_zcr_2};
            A_THR_ZCR_3: read_data = {22'b0, r_thr_zcr_3};
            A_SCORE_LVL: read_data = {25'b0, r_fatigue_score, 1'b0, r_caution_score};
            A_HOLD:      read_data = {29'b0, r_hold};
            A_IRQ:       read_data = {29'b0, r_irq_status};
            A_ID:        read_data = ID_VALUE;
            default:   begin read_data = 32'h0; read_hit = 1'b0; end
        endcase
    end

    always @(posedge clk) begin
        if (rst) begin
            s_axi_rvalid <= 1'b0;
            s_axi_rdata  <= 32'b0;
            s_axi_rresp  <= RESP_OKAY;
        end else if (ar_now) begin
            s_axi_rvalid <= 1'b1;
            s_axi_rdata  <= read_data;
            s_axi_rresp  <= read_hit ? RESP_OKAY : RESP_SLVERR;
        end else if (s_axi_rvalid && s_axi_rready) begin
            s_axi_rvalid <= 1'b0;
        end
    end
endmodule
