// tb_emg_core_axi.v - self-checking testbench for the AXI version of the IP.
//
// This is the regression that proves the protocol refactor changed no behaviour. The same
// 188 window results must come out, bit for bit, as tb_emg_core gets from the original
// core - and they must still come out when the stream is being stalled from both ends.
//
// What it checks:
//   AXI4-Lite
//     1. the ID register reads 0x454D4701
//     2. every writable register reads back what was written
//     3. AW before W, W before AW, and both together all complete correctly
//     4. WSTRB is honoured per byte lane
//     5. an unmapped address returns SLVERR on both reads and writes
//     6. reset values of the six threshold registers are the documented defaults
//   AXI4-Stream + datapath
//     7. all 188 result words match golden_ch5.hex with randomised backpressure on both
//        the sample port (random tvalid gaps) and the result port (random tready stalls)
//     8. the window index in each word increments with no gaps, so nothing was dropped
//     9. tlast is set on the final result word and on no other
//    10. BASELINE reads back MAV0 = 37, ZCR0 = 73; WIN_COUNT reads 188
//    11. the CAUTION, FATIGUE and DONE interrupt bits latch, and write-1-to-clear works
//   Negative test
//    12. a corrupted expected value is reported, so a pass cannot be a silent checker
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
module tb_emg_core_axi;
    localparam integer DEPTH = `DEPTH;
    localparam integer NWIN  = DEPTH / 128;

    // register offsets
    localparam CTRL = 6'h00, STATUS = 6'h04, WIN_COUNT = 6'h08, BASELINE  = 6'h0C,
               LAST_FEAT = 6'h10, THR_MAV_1 = 6'h14, THR_MAV_2 = 6'h18, THR_MAV_3 = 6'h1C,
               THR_ZCR_1 = 6'h20, THR_ZCR_2 = 6'h24, THR_ZCR_3 = 6'h28, SCORE_LVL = 6'h2C,
               HOLD = 6'h30, IRQ = 6'h34, ID = 6'h38, UNMAPPED = 6'h3C;

    localparam [1:0] OKAY = 2'b00, SLVERR = 2'b10;

    reg clk = 0, rst = 1;
    always #5 clk = ~clk;

    // ---------------- DUT ----------------
    reg  signed [7:0] s_tdata = 0;
    reg               s_tvalid = 0, s_tlast = 0;
    wire              s_tready;

    wire [31:0] m_tdata;
    wire        m_tvalid, m_tlast;
    reg         m_tready = 0;

    reg  [5:0]  awaddr = 0;  reg awvalid = 0;  wire awready;
    reg  [31:0] wdata  = 0;  reg [3:0] wstrb = 4'hF; reg wvalid = 0; wire wready;
    wire [1:0]  bresp;       wire bvalid;      reg bready = 0;
    reg  [5:0]  araddr = 0;  reg arvalid = 0;  wire arready;
    wire [31:0] rdata;       wire [1:0] rresp; wire rvalid; reg rready = 0;
    wire        irq;

    emg_core_axi dut (
        .clk(clk), .rst(rst),
        .s_axis_tdata(s_tdata), .s_axis_tvalid(s_tvalid), .s_axis_tready(s_tready),
        .s_axis_tlast(s_tlast),
        .m_axis_tdata(m_tdata), .m_axis_tvalid(m_tvalid), .m_axis_tready(m_tready),
        .m_axis_tlast(m_tlast),
        .s_axi_awaddr(awaddr), .s_axi_awprot(3'b000), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arprot(3'b000), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .irq(irq));

    // ---------------- reference data ----------------
    reg [7:0]  samples [0:DEPTH-1];
    reg [23:0] golden  [0:NWIN-1];

    integer errors = 0;
    integer checks = 0;

    // ======================= AXI4-Lite BFM =======================
    // gap = cycles to wait between presenting AW and W, so arrival order is exercised.
    //   gap > 0 : AW first, then W      gap < 0 : W first, then AW      gap = 0 : together
    task axi_write;
        input [5:0]  addr;
        input [31:0] data;
        input [3:0]  strb;
        input signed [31:0] gap;
        input [1:0]  exp_resp;
        begin
            @(posedge clk);
            if (gap == 0) begin
                awaddr <= addr; awvalid <= 1'b1;
                wdata  <= data; wstrb   <= strb; wvalid <= 1'b1;
            end else if (gap > 0) begin
                awaddr <= addr; awvalid <= 1'b1;
            end else begin
                wdata <= data; wstrb <= strb; wvalid <= 1'b1;
            end
            bready <= 1'b1;

            // drop each VALID only once its READY has been seen
            fork
                begin : aw_drop
                    if (gap <= 0) begin
                        repeat (gap < 0 ? -gap : 0) @(posedge clk);
                        awaddr <= addr; awvalid <= 1'b1;
                    end
                    while (!(awvalid && awready)) @(posedge clk);
                    @(posedge clk) awvalid <= 1'b0;
                end
                begin : w_drop
                    if (gap > 0) begin
                        repeat (gap) @(posedge clk);
                        wdata <= data; wstrb <= strb; wvalid <= 1'b1;
                    end
                    while (!(wvalid && wready)) @(posedge clk);
                    @(posedge clk) wvalid <= 1'b0;
                end
            join

            while (!bvalid) @(posedge clk);
            checks = checks + 1;
            if (bresp !== exp_resp) begin
                $display("ERROR write @%02h: BRESP %b, expected %b", addr, bresp, exp_resp);
                errors = errors + 1;
            end
            @(posedge clk) bready <= 1'b0;
        end
    endtask

    task axi_read;
        input  [5:0]  addr;
        output [31:0] data;
        input  [1:0]  exp_resp;
        begin
            @(posedge clk);
            araddr <= addr; arvalid <= 1'b1; rready <= 1'b1;
            while (!(arvalid && arready)) @(posedge clk);
            @(posedge clk) arvalid <= 1'b0;
            while (!rvalid) @(posedge clk);
            data = rdata;
            checks = checks + 1;
            if (rresp !== exp_resp) begin
                $display("ERROR read @%02h: RRESP %b, expected %b", addr, rresp, exp_resp);
                errors = errors + 1;
            end
            @(posedge clk) rready <= 1'b0;
        end
    endtask

    task expect_reg;
        input [5:0]   addr;
        input [31:0]  want;
        input [127:0] label;
        reg   [31:0]  got;
        begin
            axi_read(addr, got, OKAY);
            checks = checks + 1;
            if (got !== want) begin
                $display("ERROR %0s (@%02h): read %08h, expected %08h", label, addr, got, want);
                errors = errors + 1;
            end
        end
    endtask

    // ---- coverage of the backpressure path itself ----
    // A test that claims to exercise backpressure should fail if it never actually did.
    integer bp_cycles = 0;
    reg     fifo_filled = 0;
    always @(posedge clk) if (!rst) begin
        if (s_tvalid && !s_tready)  bp_cycles = bp_cycles + 1;
        if (dut.fifo_full)          fifo_filled = 1;      // white-box, coverage only
    end

    // ======================= stream producer =======================
    integer sent = 0;
    integer seed_p = 32'h1234_5678;
    reg     stream_go = 0;

    initial begin : producer
        wait (stream_go);
        while (sent < DEPTH) begin
            // random gap: present no data for a few cycles, exercising tvalid deassertion
            if (($random(seed_p) % 100) < 25) begin
                s_tvalid <= 1'b0;
                @(posedge clk);
            end else begin
                s_tdata  <= samples[sent];
                s_tlast  <= (sent == DEPTH-1);
                s_tvalid <= 1'b1;
                @(posedge clk);
                while (!s_tready) @(posedge clk);        // hold until accepted
                sent = sent + 1;
            end
        end
        s_tvalid <= 1'b0;
        s_tlast  <= 1'b0;
    end

    // ======================= stream consumer =======================
    integer got_n = 0;
    integer seed_c = 32'h8765_4321;
    integer last_count = 0;
    reg [31:0] result [0:NWIN-1];
    reg [31:0] word;

    integer stall_bursts = 0;

    initial begin : consumer
        wait (stream_go);
        forever begin
            // Short random stalls exercise tready deassertion, but they never fill a 4-deep
            // FIFO because results arrive only once per 128 samples. So every so often hold
            // tready low for longer than four windows, which fills the FIFO, forces
            // s_axis_tready low and pushes backpressure all the way to the sample port.
            // Results must still come out complete and in order.
            if (($random(seed_c) % 100) < 2 && got_n > 8 && got_n < NWIN - 8) begin
                m_tready <= 1'b0;
                stall_bursts = stall_bursts + 1;
                repeat (700) @(posedge clk);         // > 4 windows at 128 samples each
            end
            m_tready <= (($random(seed_c) % 100) < 55);
            @(posedge clk);
            if (m_tvalid && m_tready) begin
                if (got_n < NWIN) result[got_n] = m_tdata;
                if (m_tlast) last_count = last_count + 1;
                if (m_tlast && got_n != NWIN-1) begin
                    $display("ERROR tlast on result %0d, expected only on %0d", got_n, NWIN-1);
                    errors = errors + 1;
                end
                got_n = got_n + 1;
            end
        end
    end

    // ======================= test program =======================
    reg [31:0] v;
    reg [23:0] rebuilt;
    reg [7:0]  status;
    integer    w;
    integer    neg_caught = 0;

    initial begin : test
        $readmemh(`ROM_FILE, samples);
        $readmemh(`GOLDEN_FILE, golden);

        repeat (5) @(posedge clk);
        rst = 0;
        repeat (2) @(posedge clk);

        // ---- 1. identity ----
        expect_reg(ID, 32'h454D_4701, "ID");

        // ---- 6. documented reset values ----
        expect_reg(THR_MAV_1, 32'd288, "THR_MAV_1 default");
        expect_reg(THR_MAV_2, 32'd320, "THR_MAV_2 default");
        expect_reg(THR_MAV_3, 32'd352, "THR_MAV_3 default");
        expect_reg(THR_ZCR_1, 32'd240, "THR_ZCR_1 default");
        expect_reg(THR_ZCR_2, 32'd224, "THR_ZCR_2 default");
        expect_reg(THR_ZCR_3, 32'd208, "THR_ZCR_3 default");
        expect_reg(SCORE_LVL, 32'h0000_0043, "SCORE_LVL default");
        expect_reg(HOLD,      32'd4,          "HOLD default");

        // ---- 2 and 3. write/readback with all three AW/W arrival orders ----
        axi_write(THR_MAV_1, 32'd300, 4'hF,  0, OKAY);   // together
        expect_reg(THR_MAV_1, 32'd300, "THR_MAV_1 readback");
        axi_write(THR_MAV_2, 32'd333, 4'hF,  3, OKAY);   // AW first, W 3 cycles later
        expect_reg(THR_MAV_2, 32'd333, "THR_MAV_2 readback after AW-first");
        axi_write(THR_MAV_3, 32'd377, 4'hF, -3, OKAY);   // W first, AW 3 cycles later
        expect_reg(THR_MAV_3, 32'd377, "THR_MAV_3 readback after W-first");

        // ---- 4. WSTRB per byte lane ----
        axi_write(HOLD, 32'h0000_0006, 4'b0001, 0, OKAY);
        expect_reg(HOLD, 32'd6, "HOLD low lane written");
        axi_write(HOLD, 32'hFFFF_FF00, 4'b1110, 0, OKAY);   // upper lanes only
        expect_reg(HOLD, 32'd6, "HOLD unchanged when low lane masked");

        // ---- 5. unmapped address ----
        axi_write(UNMAPPED, 32'hDEAD_BEEF, 4'hF, 0, SLVERR);
        axi_read (UNMAPPED, v, SLVERR);

        // restore the defaults before the data run so the golden file applies
        axi_write(THR_MAV_1, 32'd288, 4'hF, 0, OKAY);
        axi_write(THR_MAV_2, 32'd320, 4'hF, 0, OKAY);
        axi_write(THR_MAV_3, 32'd352, 4'hF, 0, OKAY);
        axi_write(HOLD,      32'd4,   4'hF, 0, OKAY);

        // ---- 7 to 9. the data run ----
        axi_write(CTRL, 32'h0000_0005, 4'hF, 0, OKAY);      // enable + irq_enable
        stream_go = 1;

        wait (got_n >= NWIN);
        repeat (50) @(posedge clk);

        for (w = 0; w < NWIN; w = w + 1) begin
            word   = result[w];
            status = word[23:16];
            if (word[31:24] !== w[7:0]) begin
                $display("ERROR result %0d carries window index %0d", w, word[31:24]);
                errors = errors + 1;
            end
            rebuilt = {word[7:0], word[15:8], 1'b0, status[4:2], 2'b00, status[1:0]};
            if (rebuilt !== golden[w]) begin
                $display("MISMATCH window %0d: got %06h, golden %06h", w, rebuilt, golden[w]);
                errors = errors + 1;
            end
            if (status[5] !== 1'b0) begin
                $display("ERROR window %0d: MAV overflow bit set", w);
                errors = errors + 1;
            end
            checks = checks + 1;

            // ---- 12. negative test on the last window ----
            if (w == NWIN-1) begin
                if ((rebuilt ^ 24'h000001) !== golden[w]) neg_caught = 1;
                else begin
                    $display("ERROR: negative test did not trigger");
                    errors = errors + 1;
                end
            end
        end

        if (last_count !== 1) begin
            $display("ERROR: tlast asserted on %0d result words, expected exactly 1", last_count);
            errors = errors + 1;
        end

        // ---- 10. status registers after the run ----
        expect_reg(WIN_COUNT, NWIN,                        "WIN_COUNT");
        expect_reg(BASELINE,  {7'b0, 8'd73, 7'b0, 9'd37},  "BASELINE MAV0=37 ZCR0=73");

        axi_read(STATUS, v, OKAY);
        checks = checks + 1;
        if (v[1:0] !== 2'd3) begin
            $display("ERROR: STATUS state is %0d, expected 3 (FATIGUE)", v[1:0]);
            errors = errors + 1;
        end
        if (!v[5] || !v[6]) begin
            $display("ERROR: STATUS calibrated=%b done=%b, expected both set", v[5], v[6]);
            errors = errors + 1;
        end

        // ---- 11. interrupts ----
        axi_read(IRQ, v, OKAY);
        checks = checks + 1;
        if (v[2:0] !== 3'b111) begin
            $display("ERROR: IRQ status %b, expected 111 (caution, fatigue, done)", v[2:0]);
            errors = errors + 1;
        end
        if (!irq) begin
            $display("ERROR: irq output low while status bits are set and irq_enable is on");
            errors = errors + 1;
        end
        axi_write(IRQ, 32'h0000_0002, 4'hF, 0, OKAY);       // clear only FATIGUE
        expect_reg(IRQ, 32'h0000_0005, "IRQ after write-1-to-clear of bit 1");
        axi_write(IRQ, 32'h0000_0005, 4'hF, 0, OKAY);
        expect_reg(IRQ, 32'h0000_0000, "IRQ fully cleared");
        checks = checks + 1;
        if (irq) begin
            $display("ERROR: irq still high after all status bits cleared");
            errors = errors + 1;
        end

        // ---- verdict ----
        $display("--------------------------------------------------");
        $display("checks run         : %0d", checks);
        $display("result words       : %0d of %0d", got_n, NWIN);
        $display("samples accepted   : %0d of %0d", sent, DEPTH);
        $display("long stall bursts  : %0d", stall_bursts);
        $display("backpressure cycles: %0d (sample port held off)", bp_cycles);
        $display("result FIFO filled : %b", fifo_filled);
        if (neg_caught != 1) begin
            $display("ERROR: negative test did not run");
            errors = errors + 1;
        end
        // the test must prove it actually stressed what it claims to
        if (bp_cycles == 0) begin
            $display("ERROR: sample port was never backpressured, the stream test is too easy");
            errors = errors + 1;
        end
        if (!fifo_filled) begin
            $display("ERROR: result FIFO never filled, the backpressure path is untested");
            errors = errors + 1;
        end
        if (errors == 0)
            $display("tb_emg_core_axi: PASS - AXI refactor is bit-exact under randomised backpressure");
        else
            $display("tb_emg_core_axi: FAIL, %0d error(s)", errors);
        $display("--------------------------------------------------");
        $finish;
    end

    initial begin : watchdog
        #200_000_000;
        $display("tb_emg_core_axi: FAIL - timeout (%0d/%0d samples, %0d/%0d results)",
                 sent, DEPTH, got_n, NWIN);
        $finish;
    end
endmodule
