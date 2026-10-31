# Real-Time EMG Muscle-Fatigue Detection on FPGA

Hardware that watches a surface-EMG signal and warns before a muscle gives out, implemented
in Verilog on a Spartan-7 with no processor, no divider and no FFT. It exists in two forms:
a self-contained board demo, and the same detector packaged as an AXI4-Lite / AXI4-Stream IP
block with a constrained-random, coverage-driven verification environment.

Fatigue shows up in sEMG two ways at once: the amplitude rises as more motor units are
recruited and fire in sync, and the spectrum shifts downward as conduction velocity drops.
This design tracks the first with **mean absolute value** and the second with **zero-crossing
rate**, and requires both before it calls fatigue — because amplitude alone also rises when
someone is simply pushing harder.

![Block diagram](report_figs/fig_block.png)

## Results

| | |
|---|---|
| Target | Spartan-7 `XC7S15FTGB196-1`, 100 MHz, single clock domain |
| Timing (Vivado, measured) | WNS **+0.863 ns**, WHS +0.188 ns, 0 failing endpoints |
| AXI IP size (Yosys estimate) | 378 LUT, 338 FF, 6 DSP, **no block RAM** |
| Latency | One result per 128-sample window = 0.64 s at 200 Hz |
| Detection, subject 1 | CAUTION at **67.2 s**, FATIGUE at **100.5 s** |
| Arithmetic | Fixed point throughout; no divider, no soft core |
| Tests | 14, all self-checking: 5 Verilog benches + 9 cocotb |

![Score over time](report_figs/fig_score.png)

## Verification

The part worth reading. Three independent layers, all runnable on a laptop with open-source
tools — no licensed simulator.

**1. Bit-exact golden model.** A Python integer model (`python/golden_model.py`) is the
reference. The RTL is compared against it on **every one of the 188 windows**, not on a
summary statistic. Every arithmetic shortcut in the hardware — the Q6 running mean, the
shift-only averages, the deadband zero-crossing counter — is reproduced exactly in Python,
so a mismatch anywhere is a real divergence rather than a rounding difference.

**2. Constrained-random cocotb regression** (`verif/`). Real AXI bus-functional models drive
the IP. The scoreboard imports the golden model and runs it *live* rather than comparing
against stored vectors, which is what makes the headline test possible: since the thresholds
are now AXI registers, `test_random_thresholds` picks random Q8 numerators plus random score
levels and hold counts, writes them over AXI4-Lite, soft-resets the datapath, streams the
samples, and re-runs the Python model with exactly those numbers. Ten independent
configurations per run. A fixed golden file cannot do that.

```
windows sampled     : 871
states hit          : [0, 1, 2, 3]
scores hit          : [0, 1, 2, 3, 4, 5]
state transitions   : [(0,1), (1,2), (1,3), (2,3)]
AXI responses hit   : [0, 2]      (OKAY, SLVERR)
backpressure seen   : True
soft reset exercised: True
all coverage goals met
** TESTS=9 PASS=9 FAIL=0 SKIP=0
```

**The regression fails if it did not test what it claims.** The coverage goals are asserted,
not printed. If a run never reaches FATIGUE, never sees a SLVERR, or never backpressures the
sample port, it goes red even though every functional check passed. This caught a real
weakness: an earlier version stalled the result consumer randomly but never for longer than
a window, so the 4-deep FIFO never filled — deleting backpressure from the design entirely
did not make the test fail. Long stall bursts fixed it.

**3. Mutation testing.** A passing regression proves nothing unless it can fail. Each of
these was injected into the RTL and had to be caught:

| Mutation | Caught by |
|---|---|
| One threshold register swapped for another in a comparator | scoreboard, window 12 |
| `soft_reset` no longer clears the datapath | soft-reset test — *"window 0: state 1, model 0"* |
| Result FIFO never reports full | backpressure test, after it was strengthened |
| Threshold reset value off by one | reset-values test |
| Unmapped address returns OKAY instead of SLVERR | SLVERR test |

**Lint found two real defects** a simulator never would: a signal named `cross`, which is a
reserved covergroup keyword in SystemVerilog, and the `BASELINE` register concatenating to
31 bits instead of 32. Both testbenches had agreed with the RTL, so only the static tool
caught the second one.

## Running it

```bash
./run_sim.sh                                   # 5 Verilog testbenches (Icarus)
./lint.sh                                      # Verilator, both top levels

python3 -m venv .venv && source .venv/bin/activate
pip install -r verif/requirements.txt
make -C verif                                  # 9 cocotb tests, ~3 s
```

Waveforms, one test at a time:

```bash
make -C verif WAVES=1 TESTCASE=test_backpressure_is_transparent
surfer verif/sim_build/emg_core_axi.fst
```

Requires `iverilog`, `verilator` and Python 3.9+. Vivado is only needed to build a bitstream.

## Architecture

```
axis_rom_source ──[AXI4-Stream 8b]──> emg_core_axi ──[AXI4-Stream 32b]──> consumer
  (or a live ADC,                          ▲
   or a UVM/cocotb driver)            [AXI4-Lite]  control, status, thresholds
```

The sample memory is deliberately **not** part of the IP. It used to be, which meant the
"system" could only ever analyse one subject's one channel. Moving it out behind an
AXI4-Stream port is what turns a demo into something reusable, and it is why the IP needs no
block RAM.

Backpressure is real in both directions. Results enter a 4-deep FIFO; if a consumer stalls
long enough to fill it, `s_axis_tready` drops and the producer is held off. Nothing is
silently dropped.

### Signal chain

| Stage | What it does | Cost |
|---|---|---|
| DC removal | Shift-only first-order IIR, `y = x - (m>>6)`, corner ≈ 0.5 Hz | no multiplier |
| Windowing | 128 samples = 0.64 s | power of two → shift |
| MAV | `sum(|y|) >> 7` | adder + shift |
| ZCR | sign changes outside a ±4 LSB deadband | comparator + counter |
| Calibration | first 8 windows set the subject's own baseline | shift |
| Smoothing | mean of the last 4 windows | shift |
| Score | 6 threshold compares → 0–6 | 6 constant multiplies |
| State | CAUTION at score ≥ 3, FATIGUE at ≥ 4, each held 4 windows | — |

Design decisions worth stating:

- **Why ZCR and not an FFT.** ZCR tracks mean frequency for a comparator and a counter.
  An FFT core would dwarf the rest of the design for information this application does not
  need at that resolution.
- **Why per-subject calibration.** Absolute EMG amplitude depends on skin, electrode
  placement and gain. Ratios against a personal baseline remove all three.
- **Why FATIGUE requires a frequency point.** MAV alone can reach score 3 at most, so a pure
  amplitude rise can raise CAUTION but never FATIGUE. Pushing harder is not fatigue.
- **No dividers anywhere.** Window lengths and averages are powers of two. Thresholds are
  Q8 numerators over a fixed denominator of 256, so a compare is `smoothed*256` against
  `baseline*numerator` and the ×256 is a shift.

## AXI4-Lite register map

| Offset | Name | Access | Contents |
|---|---|---|---|
| 0x00 | `CTRL` | RW | [0] enable, [1] soft_reset (self-clearing), [2] irq_enable |
| 0x04 | `STATUS` | RO | [1:0] state, [4:2] score, [5] calibrated, [6] done, [7] overflow |
| 0x08 | `WIN_COUNT` | RO | windows processed since reset |
| 0x0C | `BASELINE` | RO | [8:0] MAV0, [23:16] ZCR0 |
| 0x10 | `LAST_FEAT` | RO | [8:0] MAV, [23:16] ZCR |
| 0x14–0x1C | `THR_MAV_1..3` | RW | Q8 numerators, defaults 288 / 320 / 352 |
| 0x20–0x28 | `THR_ZCR_1..3` | RW | Q8 numerators, defaults 240 / 224 / 208 |
| 0x2C | `SCORE_LVL` | RW | [2:0] caution score = 3, [6:4] fatigue score = 4 |
| 0x30 | `HOLD` | RW | consecutive windows required, default 4 |
| 0x34 | `IRQ` | W1C | [0] caution, [1] fatigue, [2] done |
| 0x38 | `ID` | RO | `0x454D4701` |

Protocol details implemented and tested: AW and W latched independently so any arrival order
works, `BVALID`/`RVALID` held until accepted, `WSTRB` honoured per byte lane, unmapped
addresses return `SLVERR`, and interrupt event capture ordered after the write-1-to-clear so
an event arriving in the same cycle as a clear is not lost.

## Board demo

![Board showing FATIGUE](report_figs/board_F.jpg)

A stored 120-second recording plays back from block RAM at selectable speed. The state shows
on the 7-segment display as `C` / `n` / `A` / `F`, the score as an LED bar, and a buzzer
beeps on CAUTION and faster on FATIGUE.

| Control | Function |
|---|---|
| `K1` | restart playback and recalibrate |
| `SW1`, `SW2` | speed: ×1 real time, ×2, ×5, ×10 |
| `SW15` | UART payload: window results or per-sample envelope |
| `SW16` | mute buzzer |

Measured on this board, the slide switches read 1 when **down**.

The board also streams results over UART, 8N1 at 115200. `python/uart_monitor.py` decodes it:

```
win 105  t= 67.20s  MAV= 51  ZCR= 78  score=3 [###...]  CAUTION   <-- state change
win 157  t=100.48s  MAV= 63  ZCR= 67  score=4 [####..]  FATIGUE   <-- state change
```

`constraints/pine_s7.xdc` has every pin verified against the vendor master file except the
UART transmit pin, which is marked and must be chosen from a free header pin.

## Validation across subjects

Six subjects, channel 5, thresholds tuned on subject 1 only:

| Subject | MAV at end | ZCR at end | CAUTION | FATIGUE | Played backwards |
|---|---|---|---|---|---|
| 1 | 1.46× | 0.90× | 67.2 s | 100.5 s | no alarm |
| 2 | 1.48× | 0.88× | 58.2 s | 89.6 s | no alarm |
| 3 | 1.85× | 0.97× | 27.5 s | 95.4 s | no alarm |
| 4 | 1.49× | 0.98× | 25.0 s | — | no alarm |
| 5 | 1.44× | 1.04× | 49.3 s | — | no alarm |
| 8 | 1.24× | 0.87× | 59.5 s | 77.4 s | no alarm |

CAUTION on 6/6, FATIGUE on 4/6. Playing a recording backwards — starting tired and
"recovering" — never raises an alarm, which is a cheap check that the detector is responding
to the trend and not to absolute level.

## Repository layout

```
rtl/
  emg_core_axi.v        the IP: AXI4-Stream in/out, AXI4-Lite control
  axi4lite_csr.v        AXI4-Lite slave, register map
  axis_rom_source.v     stored recording as an AXI4-Stream master
  dc_remove.v           shift-only high-pass
  feature_extract.v     MAV and ZCR per window
  fatigue_fsm.v         calibration, smoothing, scoring, state machine
  emg_core.v            the chain without AXI, used by the board top
  emg_top.v             board top level
  emg_rom_player.v      recording in block RAM
  io_helpers.v          sample tick, debounce, buzzer, 7-segment driver
  uart_tx.v             baud generator + 8N1 transmit FSM
  uart_seq.v            byte sequencer for multi-byte frames
  emg_uart_report.v     frame packing
tb/                     5 self-checking Verilog testbenches
verif/                  cocotb regression (see verif/README.md)
python/                 golden model, ROM export, analysis, UART monitor
rom/                    recording + expected per-window results
constraints/            Pine S7 pin constraints
vivado/build.tcl        creates the project and builds a bitstream
```

## Dataset

Surface EMG recordings from the **multi-channel sEMG fatigue dataset** by Ebied, Awadallah,
Abbass and El-Sharkawy, [Zenodo 5189275](https://doi.org/10.5281/zenodo.5189275), licensed
**CC BY 4.0**. Associated paper: *A Deep Learning Approach for Youth Fitness Assessment
Using sEMG*, NILES 2020, [doi:10.1109/NILES50944.2020.9257909](https://doi.org/10.1109/NILES50944.2020.9257909).

Subjects hold a 6 kg weight at a 90° elbow angle for 120 s, 8 channels at 200 Hz, 8-bit
signed, with a 50 Hz notch already applied. This repository embeds one channel of one
subject (`rom/`) so the testbenches run standalone. The full dataset is not redistributed
here — download it from Zenodo into `data/` if you want to re-run
`python/validate_subjects.py`.

## Limitations

- 200 Hz sampling covers only 0–100 Hz, so the spectral shift is weak for some subjects. A
  higher sample rate and median frequency via an FFT would be more robust.
- Thresholds were tuned on one subject and checked on five. A proper study would use all 15.
- Input is recorded data, not a live sensor. The AXI4-Stream port is the seam where an SPI
  ADC front end would attach.
- UART is transmit-only.
- This is a course and learning project, not a medical device.

## Licence

Code is MIT. The EMG data is CC BY 4.0 and belongs to its authors, cited above.
