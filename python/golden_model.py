"""Integer golden model of the EMG fatigue detector (the Verilog must match this bit-for-bit).

Input : signed 8-bit samples at 200 Hz (Zenodo multi-channel sEMG fatigue dataset)
Stages:
  1. DC removal  : m += ((x<<6) - m) >> 6 ; y = x - (m>>6)      (shift-only IIR, m starts at 0 on reset)
  2. Window      : WIN = 128 samples (0.64 s). Per window:
        MAV = sum(|y|) >> 7
        ZCR = number of sign changes between samples outside +/-DEADBAND (state-based, noise immune)
  3. CALIBRATE   : first CAL = 8 windows -> MAV0 = sum(MAV)>>3, ZCR0 = sum(ZCR)>>3
  4. MONITOR     : MAV_s / ZCR_s = mean of the last SM = 4 windows (sum >> 2)
        mav_pts = #{ MAV_s*8 > MAV0*9,  MAV_s*4 > MAV0*5,  MAV_s*8 > MAV0*11 }   (+12.5 %, +25 %, +37.5 %)
        zcr_pts = #{ ZCR_s*16 < ZCR0*15, ZCR_s*8 < ZCR0*7, ZCR_s*16 < ZCR0*13 }   (-6.25 %, -12.5 %, -18.75 %)
        score   = mav_pts + zcr_pts                                              (0..6)
  5. States (latched until reset), each needs HOLD = 4 consecutive windows:
        score >= 3 -> CAUTION ; score >= 4 -> FATIGUE
No division anywhere: every compare is a multiply by a small constant.
"""
import numpy as np

FS = 200
WIN = 128
LOG2WIN = 7
DEADBAND = 4
CAL = 8
SM = 4
HOLD = 4
CAUTION_SCORE = 3
FATIGUE_SCORE = 4

MAV_THR = [(9, 8), (5, 4), (11, 8)]      # MAV_s * den > MAV0 * num
ZCR_THR = [(15, 16), (7, 8), (13, 16)]   # ZCR_s * den < ZCR0 * num

# Q8 form of the same thresholds: a numerator over a fixed denominator of 256, which is how
# the RTL stores them so they can be written over AXI4-Lite. Exactly equivalent to the pairs
# above, because both sides of each compare scale by the same factor:
#   ms*8 > mav0*9  ->  ms*256 > mav0*288  (x32)
MAV_THR_Q8 = [288, 320, 352]             # x9/8, x5/4, x11/8
ZCR_THR_Q8 = [240, 224, 208]             # x15/16, x7/8, x13/16
Q8_DEN = 256

ST_CAL, ST_MON, ST_CAUTION, ST_FATIGUE = 0, 1, 2, 3


def dc_remove(x):
    m = 0
    y = np.empty(len(x), dtype=np.int32)
    for i, v in enumerate(np.asarray(x, dtype=np.int32)):
        y[i] = int(v) - (m >> 6)
        m += ((int(v) << 6) - m) >> 6
    return y


def features(y):
    n = len(y) // WIN
    mav_l, zcr_l = [], []
    for k in range(n):
        w = y[k * WIN:(k + 1) * WIN]
        mav_l.append(int(np.abs(w).sum()) >> LOG2WIN)
        c, st = 0, 0
        for v in w:
            if v > DEADBAND:
                if st == -1:
                    c += 1
                st = 1
            elif v < -DEADBAND:
                if st == 1:
                    c += 1
                st = -1
        zcr_l.append(c)
    return np.array(mav_l), np.array(zcr_l)


def run(mav, zcr, mav_thr=None, zcr_thr=None,
        caution_score=CAUTION_SCORE, fatigue_score=FATIGUE_SCORE, hold=HOLD):
    """Return per-window (score, state) arrays plus the baselines.

    Thresholds are Q8 numerators over a denominator of 256, matching the RTL's programmable
    registers. Called with no threshold arguments it reproduces the original hard-coded
    behaviour exactly, so existing scripts and the stored golden vectors are unaffected.
    """
    mav_thr = MAV_THR_Q8 if mav_thr is None else list(mav_thr)
    zcr_thr = ZCR_THR_Q8 if zcr_thr is None else list(zcr_thr)
    n = len(mav)
    mav0 = int(mav[:CAL].sum()) >> 3
    zcr0 = int(zcr[:CAL].sum()) >> 3
    score = np.zeros(n, dtype=int)
    state = np.zeros(n, dtype=int)
    cur, run_c, run_f = ST_CAL, 0, 0
    for k in range(n):
        if k < CAL:
            state[k] = ST_CAL
            continue
        if cur == ST_CAL:
            cur = ST_MON
        if k >= CAL + SM - 1:
            ms = int(mav[k - SM + 1:k + 1].sum()) >> 2
            zs = int(zcr[k - SM + 1:k + 1].sum()) >> 2
            s = (sum(ms * Q8_DEN > mav0 * t for t in mav_thr)
                 + sum(zs * Q8_DEN < zcr0 * t for t in zcr_thr))
            score[k] = s
            run_c = run_c + 1 if s >= caution_score else 0
            run_f = run_f + 1 if s >= fatigue_score else 0
            if run_f >= hold:
                cur = ST_FATIGUE
            elif run_c >= hold and cur < ST_CAUTION:
                cur = ST_CAUTION
        state[k] = cur
    return score, state, mav0, zcr0
