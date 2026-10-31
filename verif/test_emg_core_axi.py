"""cocotb regression for emg_core_axi - the AXI4-Lite + AXI4-Stream EMG fatigue detector.

Runs on Icarus Verilog, so it needs no licensed simulator and no Vivado:

    pip install -r requirements.txt
    make                                  # whole regression
    make TESTCASE=test_random_thresholds  # one test
    make WAVES=1                          # also dump waves

This is structured the way a UVM environment is, with the same separation of concerns,
because the concepts transfer directly:

    UVM                         here
    ----------------------      --------------------------------------------
    uvm_driver / sequencer      AxiLiteMaster, AxiStreamSource (cocotbext-axi)
    uvm_monitor                 AxiStreamSink, plus the sampling coroutines
    uvm_sequence                the async test bodies and the pause generators
    uvm_scoreboard              check_against_model(), which calls the real golden model
    covergroup                  Coverage, reported and *enforced* by the last test
    uvm_config_db               the Emg helper handed to each test

The scoreboard is not comparing against pre-generated vectors. It imports
python/golden_model.py and runs it live, which is what makes the randomised-threshold test
possible: the thresholds are now AXI registers, so the test can pick six random values, write
them to the DUT, run the Python model with those same values, and require the two to agree.
"""
import os
import random
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge
from cocotbext.axi import (AxiLiteBus, AxiLiteMaster, AxiStreamBus, AxiStreamSink,
                           AxiStreamSource)

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "python"))
import numpy as np                      # noqa: E402
import golden_model as gm               # noqa: E402

# ---------------------------------------------------------------------------
# register map (see rtl/axi4lite_csr.v)
# ---------------------------------------------------------------------------
CTRL, STATUS, WIN_COUNT, BASELINE, LAST_FEAT = 0x00, 0x04, 0x08, 0x0C, 0x10
THR_MAV = [0x14, 0x18, 0x1C]
THR_ZCR = [0x20, 0x24, 0x28]
SCORE_LVL, HOLD, IRQ, ID, UNMAPPED = 0x2C, 0x30, 0x34, 0x38, 0x3C

CTRL_ENABLE, CTRL_SOFT_RESET, CTRL_IRQ_EN = 1 << 0, 1 << 1, 1 << 2
RESP_OKAY, RESP_SLVERR = 0, 2

WIN = gm.WIN                            # 128 samples per window
ROM = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "rom", "emg_ch5.hex")

# The full 188-window recording runs in a couple of seconds, so it is the default.
# Set EMG_QUICK=1 to use a 60-window slice while iterating on the testbench.
QUICK = os.environ.get("EMG_QUICK", "0") == "1"


# ---------------------------------------------------------------------------
# functional coverage
# ---------------------------------------------------------------------------
class Coverage:
    """Stands in for a SystemVerilog covergroup. Shared across every test in the run."""

    def __init__(self):
        self.states = set()
        self.scores = set()
        self.transitions = set()
        self.axi_resp = set()
        self.backpressured = False
        self.soft_reset_done = False
        self.windows = 0

    def sample_window(self, score, state, prev_state):
        self.states.add(state)
        self.scores.add(score)
        if prev_state is not None and prev_state != state:
            self.transitions.add((prev_state, state))
        self.windows += 1

    def report(self, log):
        log.info("---------------- functional coverage ----------------")
        log.info("windows sampled    : %d", self.windows)
        log.info("states hit         : %s of {0,1,2,3}", sorted(self.states))
        log.info("scores hit         : %s", sorted(self.scores))
        log.info("state transitions  : %s", sorted(self.transitions))
        log.info("AXI responses hit  : %s (0=OKAY, 2=SLVERR)", sorted(self.axi_resp))
        log.info("backpressure seen  : %s", self.backpressured)
        log.info("soft reset exercised: %s", self.soft_reset_done)
        log.info("-----------------------------------------------------")


COV = Coverage()


# ---------------------------------------------------------------------------
# stimulus shaping
# ---------------------------------------------------------------------------
def steady_pause(prob, seed):
    """Short random gaps - exercises tvalid/tready deassertion."""
    rnd = random.Random(seed)
    while True:
        yield rnd.random() < prob


def bursty_pause(seed):
    """Short gaps plus occasional long stalls.

    The long ones matter. A result arrives only once per 128 samples, so short stalls never
    fill a 4-deep FIFO and the backpressure path goes untested. A stall longer than four
    windows fills it and forces s_axis_tready low.
    """
    rnd = random.Random(seed)
    while True:
        if rnd.random() < 0.004:
            for _ in range(rnd.randint(600, 900)):
                yield True
        yield rnd.random() < 0.40


# ---------------------------------------------------------------------------
# environment
# ---------------------------------------------------------------------------
class Emg:
    def __init__(self, dut):
        self.dut = dut
        self.log = dut._log
        self.csr = AxiLiteMaster(AxiLiteBus.from_prefix(dut, "s_axi"), dut.clk, dut.rst)
        self.src = AxiStreamSource(AxiStreamBus.from_prefix(dut, "s_axis"), dut.clk, dut.rst)
        self.sink = AxiStreamSink(AxiStreamBus.from_prefix(dut, "m_axis"), dut.clk, dut.rst)

    async def reset(self):
        self.dut.rst.value = 1
        await ClockCycles(self.dut.clk, 5)
        self.dut.rst.value = 0
        await ClockCycles(self.dut.clk, 2)

    async def wr(self, addr, value):
        """Full 32-bit register write (all four byte strobes set)."""
        op = await self.csr.write(addr, value.to_bytes(4, "little"))
        COV.axi_resp.add(int(op.resp))
        return int(op.resp)

    async def wr_bytes(self, addr, data):
        """Partial write. cocotbext-axi derives WSTRB from the offset and length, so writing
        1 byte at a word address asserts only WSTRB[0], and 3 bytes at addr+1 asserts [3:1].
        """
        op = await self.csr.write(addr, bytes(data))
        COV.axi_resp.add(int(op.resp))
        return int(op.resp)

    async def rd(self, addr):
        op = await self.csr.read(addr, 4)
        COV.axi_resp.add(int(op.resp))
        return int.from_bytes(op.data, "little"), int(op.resp)

    async def expect(self, addr, want, label):
        got, resp = await self.rd(addr)
        assert resp == RESP_OKAY, f"{label}: RRESP {resp}"
        assert got == want, f"{label}: read 0x{got:08X}, expected 0x{want:08X}"

    async def set_thresholds(self, mav_thr, zcr_thr, caution, fatigue, hold):
        for addr, t in zip(THR_MAV, mav_thr):
            await self.wr(addr, t)
        for addr, t in zip(THR_ZCR, zcr_thr):
            await self.wr(addr, t)
        await self.wr(SCORE_LVL, (fatigue << 4) | caution)
        await self.wr(HOLD, hold)

    async def watch_backpressure(self):
        """Monitor: records whether the sample port was ever held off."""
        while True:
            await RisingEdge(self.dut.clk)
            if self.dut.s_axis_tvalid.value == 1 and self.dut.s_axis_tready.value == 0:
                COV.backpressured = True

    async def stream(self, samples):
        """Send samples as one AXI-Stream frame (tlast on the final one) and collect results.

        Each result beat is 32 bits and arrives little-endian on the byte lanes, so the bytes
        come out in the order (MAV low, ZCR, status, window index).
        """
        await self.src.send(bytes(int(v) & 0xFF for v in samples))
        # recv() returns only when tlast is seen, so getting a frame at all proves tlast was
        # asserted. Its length proves tlast landed in the right place: short means tlast came
        # early, and if it never came this would block until the test times out.
        frame = await self.sink.recv()
        data = bytes(frame.tdata)
        assert len(data) % 4 == 0, \
            f"result stream was {len(data)} bytes, not a whole number of 32-bit words"
        return [tuple(data[i:i + 4]) for i in range(0, len(data), 4)]


# ---------------------------------------------------------------------------
# reference model + scoreboard
# ---------------------------------------------------------------------------
def load_samples():
    with open(ROM) as fh:
        vals = [int(line.strip(), 16) for line in fh if line.strip()]
    arr = np.array(vals, dtype=np.int32)
    arr[arr > 127] -= 256                     # the file stores two's-complement bytes
    return arr


def model(samples, mav_thr=None, zcr_thr=None, caution=None, fatigue=None, hold=None):
    """Run the real golden model over these samples with these thresholds."""
    y = gm.dc_remove(samples)
    mav, zcr = gm.features(y)
    kw = {}
    if mav_thr is not None:
        kw.update(mav_thr=mav_thr, zcr_thr=zcr_thr)
    if caution is not None:
        kw.update(caution_score=caution, fatigue_score=fatigue, hold=hold)
    score, state, mav0, zcr0 = gm.run(mav, zcr, **kw)
    return mav, zcr, score, state, mav0, zcr0


def check_against_model(log, results, mav, zcr, score, state, label):
    """Scoreboard: every window of the DUT stream against every window of the model."""
    assert len(results) == len(mav), \
        f"{label}: DUT produced {len(results)} windows, model has {len(mav)}"

    prev = None
    for k, (mav_lo, zcr_b, status, win_idx) in enumerate(results):
        dut_mav8 = (status >> 5) & 1
        dut_score = (status >> 2) & 0x7
        dut_state = status & 0x3

        assert win_idx == k & 0xFF, \
            f"{label} window {k}: stream says index {win_idx} - a result was dropped"
        assert dut_mav8 == 0, f"{label} window {k}: MAV overflow bit set"
        assert mav_lo == int(mav[k]) & 0xFF, \
            f"{label} window {k}: MAV {mav_lo}, model {int(mav[k])}"
        assert zcr_b == int(zcr[k]), \
            f"{label} window {k}: ZCR {zcr_b}, model {int(zcr[k])}"
        assert dut_score == int(score[k]), \
            f"{label} window {k}: score {dut_score}, model {int(score[k])}"
        assert dut_state == int(state[k]), \
            f"{label} window {k}: state {dut_state}, model {int(state[k])}"

        COV.sample_window(int(score[k]), int(state[k]), prev)
        prev = int(state[k])

    log.info("%s: %d windows match the golden model", label, len(results))


async def bringup(dut, enable=True):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    env = Emg(dut)
    await env.reset()
    cocotb.start_soon(env.watch_backpressure())
    if enable:
        await env.wr(CTRL, CTRL_ENABLE | CTRL_IRQ_EN)
    return env


# ===========================================================================
# tests
# ===========================================================================
@cocotb.test()
async def test_id_and_reset_values(dut):
    """Identity register and every documented reset value."""
    env = await bringup(dut, enable=False)

    await env.expect(ID, 0x454D4701, "ID")
    for addr, want in zip(THR_MAV, gm.MAV_THR_Q8):
        await env.expect(addr, want, f"THR_MAV @{addr:02X} default")
    for addr, want in zip(THR_ZCR, gm.ZCR_THR_Q8):
        await env.expect(addr, want, f"THR_ZCR @{addr:02X} default")
    await env.expect(SCORE_LVL, (gm.FATIGUE_SCORE << 4) | gm.CAUTION_SCORE, "SCORE_LVL default")
    await env.expect(HOLD, gm.HOLD, "HOLD default")
    await env.expect(WIN_COUNT, 0, "WIN_COUNT after reset")
    await env.expect(IRQ, 0, "IRQ after reset")

    # the defaults in the RTL must be the same numbers the Python model defaults to,
    # or every other test in this file is comparing against the wrong reference
    env.log.info("RTL and model threshold defaults agree: %s %s",
                 gm.MAV_THR_Q8, gm.ZCR_THR_Q8)


@cocotb.test()
async def test_register_readback(dut):
    """Randomised write/readback of every writable register, plus byte strobes."""
    env = await bringup(dut, enable=False)
    rnd = random.Random(2026)

    for _ in range(12):
        vals = [rnd.randrange(0, 1024) for _ in range(6)]
        for addr, v in zip(THR_MAV + THR_ZCR, vals):
            await env.wr(addr, v)
        for addr, v in zip(THR_MAV + THR_ZCR, vals):
            await env.expect(addr, v, f"threshold @{addr:02X} readback")

        caution, fatigue, hold = rnd.randrange(8), rnd.randrange(8), rnd.randrange(8)
        await env.wr(SCORE_LVL, (fatigue << 4) | caution)
        await env.wr(HOLD, hold)
        await env.expect(SCORE_LVL, (fatigue << 4) | caution, "SCORE_LVL readback")
        await env.expect(HOLD, hold, "HOLD readback")

    # WSTRB: a lane that is not strobed must not change the register
    await env.wr(HOLD, 5)
    await env.wr_bytes(HOLD + 1, b"\xff\xff\xff")    # upper three lanes only
    await env.expect(HOLD, 5, "HOLD unchanged when its byte lane is not strobed")
    await env.wr_bytes(HOLD, b"\x06")                # low lane only
    await env.expect(HOLD, 6, "HOLD written through the low lane alone")


@cocotb.test()
async def test_unmapped_address_slverr(dut):
    """An address outside the map must answer SLVERR, not OKAY."""
    env = await bringup(dut, enable=False)

    resp = await env.wr(UNMAPPED, 0xDEADBEEF)
    assert resp == RESP_SLVERR, f"write to unmapped address returned {resp}, expected SLVERR"
    _, resp = await env.rd(UNMAPPED)
    assert resp == RESP_SLVERR, f"read of unmapped address returned {resp}, expected SLVERR"

    # and the slave must still work afterwards
    await env.expect(ID, 0x454D4701, "ID still readable after a SLVERR")


@cocotb.test()
async def test_recording_default_thresholds(dut):
    """The stored recording through the IP, checked window by window against the model."""
    env = await bringup(dut)

    samples = load_samples()
    if QUICK:
        samples = samples[:60 * WIN]
    mav, zcr, score, state, mav0, zcr0 = model(samples)

    results = await env.stream(samples)
    check_against_model(env.log, results, mav, zcr, score, state, "default thresholds")

    await env.expect(WIN_COUNT, len(mav), "WIN_COUNT")
    await env.expect(BASELINE, (int(zcr0) << 16) | int(mav0), f"BASELINE MAV0={mav0} ZCR0={zcr0}")

    status, _ = await env.rd(STATUS)
    assert (status >> 5) & 1, "STATUS.calibrated not set"
    assert (status >> 6) & 1, "STATUS.done not set after tlast"
    assert (status >> 7) & 1 == 0, "STATUS.overflow set unexpectedly"


@cocotb.test()
async def test_backpressure_is_transparent(dut):
    """Same recording, both ports randomly stalled. Results must be identical.

    The sink uses long stall bursts so the result FIFO actually fills and the sample port is
    genuinely held off - without that, this test would pass even on a design with no
    backpressure at all.
    """
    env = await bringup(dut)
    env.src.set_pause_generator(steady_pause(0.25, seed=11))
    env.sink.set_pause_generator(bursty_pause(seed=22))

    samples = load_samples()
    if QUICK:
        samples = samples[:60 * WIN]
    mav, zcr, score, state, _, _ = model(samples)

    results = await env.stream(samples)
    check_against_model(env.log, results, mav, zcr, score, state, "with backpressure")

    assert COV.backpressured, \
        "the sample port was never held off - this test did not exercise backpressure"


@cocotb.test()
async def test_random_thresholds(dut):
    """Randomise the thresholds over AXI, then require the model to agree.

    This is the test the refactor bought us. The thresholds used to be constants welded into
    the comparators, so the only possible reference was one fixed golden file. Now they are
    registers, so each iteration picks six random Q8 numerators plus random score levels and
    hold count, writes them in, and re-runs the Python model with exactly those numbers.
    """
    env = await bringup(dut)
    rnd = random.Random(7)

    samples = load_samples()[:45 * WIN]
    iterations = 4 if QUICK else 10

    for it in range(iterations):
        # spread around the defaults, wide enough to move the state machine around
        mav_thr = sorted(rnd.randrange(256, 420) for _ in range(3))
        zcr_thr = sorted((rnd.randrange(170, 300) for _ in range(3)), reverse=True)
        caution = rnd.randint(1, 4)
        fatigue = rnd.randint(caution, 6)
        hold = rnd.randint(1, 6)

        await env.set_thresholds(mav_thr, zcr_thr, caution, fatigue, hold)
        await env.wr(CTRL, CTRL_ENABLE | CTRL_IRQ_EN | CTRL_SOFT_RESET)   # clear the datapath
        await ClockCycles(dut.clk, 4)
        await env.expect(WIN_COUNT, 0, "WIN_COUNT cleared by soft reset")

        mav, zcr, score, state, _, _ = model(samples, mav_thr, zcr_thr, caution, fatigue, hold)
        results = await env.stream(samples)
        check_against_model(
            env.log, results, mav, zcr, score, state,
            f"iter {it}: mav={mav_thr} zcr={zcr_thr} c={caution} f={fatigue} hold={hold}")

    COV.soft_reset_done = True


@cocotb.test()
async def test_soft_reset_restarts_calibration(dut):
    """Soft reset must clear the datapath but keep the registers.

    Without it, a second recording would be scored against the first subject's baseline.
    """
    env = await bringup(dut)

    samples = load_samples()
    first, second = samples[:20 * WIN], samples[:45 * WIN]

    custom = [300, 330, 360]
    await env.set_thresholds(custom, [235, 220, 200], 2, 5, 3)
    await env.stream(first)
    cnt, _ = await env.rd(WIN_COUNT)
    assert cnt == 20, f"WIN_COUNT was {cnt} after 20 windows"

    await env.wr(CTRL, CTRL_ENABLE | CTRL_IRQ_EN | CTRL_SOFT_RESET)
    await ClockCycles(dut.clk, 4)
    await env.expect(WIN_COUNT, 0, "WIN_COUNT cleared")
    await env.expect(THR_MAV[0], custom[0], "thresholds survive a soft reset")

    # the DC filter, window counter and calibration must all have restarted, so this run
    # has to match the model started from scratch
    mav, zcr, score, state, _, _ = model(second, custom, [235, 220, 200], 2, 5, 3)
    results = await env.stream(second)
    check_against_model(env.log, results, mav, zcr, score, state, "after soft reset")
    COV.soft_reset_done = True


@cocotb.test()
async def test_interrupts(dut):
    """Event bits latch, write-1-to-clear works, and irq follows the enable."""
    env = await bringup(dut)

    samples = load_samples()
    if QUICK:
        samples = samples[:60 * WIN]
    _, _, _, state, _, _ = model(samples)
    await env.stream(samples)

    reached = set(int(s) for s in state)
    want = 0
    if 2 in reached or 3 in reached:
        want |= 1 << 0
    if 3 in reached:
        want |= 1 << 1
    want |= 1 << 2                                   # done, tlast was sent

    irq, _ = await env.rd(IRQ)
    assert irq == want, f"IRQ status 0b{irq:03b}, expected 0b{want:03b} from states {sorted(reached)}"
    assert dut.irq.value == 1, "irq output low while status bits are set and irq_enable is on"

    await env.wr(IRQ, 1 << 1)                        # clear one bit only
    irq_after, _ = await env.rd(IRQ)
    assert irq_after == want & ~(1 << 1), \
        f"write-1-to-clear hit the wrong bits: 0b{irq_after:03b}"

    await env.wr(IRQ, 0x7)
    await env.expect(IRQ, 0, "IRQ fully cleared")
    assert dut.irq.value == 0, "irq output still high with no status bits set"


@cocotb.test()
async def test_coverage_goals(dut):
    """Last test: report coverage and fail if the regression left holes.

    A regression that passes without having reached FATIGUE, or without ever seeing
    backpressure, has not tested this design - so the goals are asserted, not just printed.
    """
    COV.report(dut._log)

    assert COV.states == {0, 1, 2, 3}, f"states not covered: missing {{0,1,2,3}} - {COV.states}"
    assert COV.scores >= {0, 3, 4}, f"score bins too thin: {sorted(COV.scores)}"
    assert (1, 2) in COV.transitions or (1, 3) in COV.transitions, \
        f"never saw a transition out of NORMAL: {sorted(COV.transitions)}"
    assert COV.axi_resp == {RESP_OKAY, RESP_SLVERR}, \
        f"AXI response coverage incomplete: {sorted(COV.axi_resp)}"
    assert COV.backpressured, "backpressure was never exercised"
    assert COV.soft_reset_done, "soft reset was never exercised"
    dut._log.info("all coverage goals met")
