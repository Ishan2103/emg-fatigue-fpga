# Verification environment

A constrained-random, self-checking, coverage-driven regression for `emg_core_axi`, built
with [cocotb](https://www.cocotb.org/) on top of Icarus Verilog. It runs on a laptop with no
licensed simulator and no Vivado.

```bash
pip install -r requirements.txt
make                                      # whole regression, about 11 s
make TESTCASE=test_random_thresholds      # one test
make EMG_QUICK=1                          # 60-window slice while iterating
make WAVES=1                              # also write sim_build/emg_core_axi.fst
```

```
** TESTS=9 PASS=9 FAIL=0 SKIP=0
```

Waveforms are off by default and are not worth dumping for a whole run. Pick one test:

```bash
make WAVES=1 TESTCASE=test_soft_reset_restarts_calibration
surfer sim_build/emg_core_axi.fst
```

## Why cocotb and not UVM

UVM needs a simulator with full SystemVerilog class support. Icarus has none, Verilator has
no UVM, and Vivado's `xsim` only exists on Windows and Linux. cocotb gives the same
*structure* on a Mac, and the concepts map one to one, so moving to UVM later is a
translation exercise rather than a new way of thinking:

| UVM | here |
|---|---|
| `uvm_driver` + `uvm_sequencer` | `AxiLiteMaster`, `AxiStreamSource` from `cocotbext-axi` |
| `uvm_monitor` | `AxiStreamSink`, plus the `watch_backpressure` coroutine |
| `uvm_sequence` | the async test bodies and the pause generators |
| `uvm_scoreboard` | `check_against_model()` |
| `covergroup` / `coverpoint` | the `Coverage` class, enforced by the final test |
| `uvm_config_db` | the `Emg` object handed to each test |
| factory override | swapping the pause generator passed to a source or sink |

## What makes this more than a smoke test

**The scoreboard calls the real model, not stored vectors.** It imports
`python/golden_model.py` and runs it live on the same samples. That is what makes the
headline test possible.

**Thresholds are randomised.** They used to be constants welded into the comparators, so the
only possible reference was one fixed golden file. Now they are AXI registers, so
`test_random_thresholds` picks six random Q8 numerators plus random score levels and a random
hold count, writes them over AXI4-Lite, soft-resets the datapath, streams the samples, and
runs the Python model *with those same numbers*. Ten independent configurations per run, each
fully checked. A fixed golden file cannot do this.

**Backpressure is stressed, not just mentioned.** A result appears only once per 128 samples,
so short random stalls never fill a 4-deep FIFO and the backpressure path would go completely
untested while the test still passed. `bursty_pause` adds occasional stalls longer than four
windows, which fills the FIFO and forces `s_axis_tready` low. This was a real bug in an
earlier version of the Verilog testbench: deleting backpressure from the design entirely did
not make it fail.

**The regression fails if it did not test what it claims.** `test_coverage_goals` runs last
and asserts the goals rather than printing them. If a run never reaches FATIGUE, never sees a
SLVERR, or never backpressures the sample port, the regression goes red even though every
functional check passed. A green run means the checks ran *and* the stimulus was interesting.

## Tests

| Test | Covers |
|---|---|
| `test_id_and_reset_values` | ID register, every documented reset value, RTL defaults match the model's |
| `test_register_readback` | randomised write/readback of all writable registers, WSTRB per byte lane |
| `test_unmapped_address_slverr` | SLVERR on read and write, slave still works afterwards |
| `test_recording_default_thresholds` | all 188 windows against the model, baselines, status flags |
| `test_backpressure_is_transparent` | same, with both ports randomly stalled, asserts backpressure happened |
| `test_random_thresholds` | 10 random threshold sets, each checked against the model |
| `test_soft_reset_restarts_calibration` | datapath clears, registers survive, calibration restarts |
| `test_interrupts` | event bits latch, write-1-to-clear, `irq` follows the enable |
| `test_coverage_goals` | asserts the coverage goals |

## Coverage reached by a full run

```
windows sampled     : 871
states hit          : [0, 1, 2, 3]
scores hit          : [0, 1, 2, 3, 4, 5]
state transitions   : [(0,1), (1,2), (1,3), (2,3)]
AXI responses hit   : [0, 2]
backpressure seen   : True
soft reset exercised: True
```

`(1,3)` is worth noticing: NORMAL straight to FATIGUE without passing through CAUTION. That
is legal in this design (a sharp enough onset skips the intermediate state) and the
randomised thresholds reach it, which the fixed-threshold recording alone does not.

## Mutation testing

A passing regression proves nothing unless it can fail. Each of these was injected into the
RTL and the regression had to catch it:

| Mutation | Caught by |
|---|---|
| `thr_mav_1` swapped for `thr_mav_2` in a comparator | scoreboard, window 12 |
| `soft_reset` no longer clears the datapath | `test_soft_reset_restarts_calibration` — "window 0: state 1, model 0" |
| result FIFO never reports full (no backpressure) | the Verilog bench, after it was fixed to stall long enough |
| threshold reset value off by one | `test_id_and_reset_values` |
| unmapped address returns OKAY | `test_unmapped_address_slverr` |

Worth doing on your own tests too: break the design on purpose and check the testbench
notices. It is the only real evidence a testbench works.
