#!/usr/bin/env python3
"""uart_monitor.py - decode the FPGA's UART report stream on a PC.

Listens on a serial port (or reads a raw capture file), finds frames by their sync byte,
verifies the checksum and prints one line per frame. This is the receiving half of
rtl/emg_uart_report.v, so the frame layout here must match the comment block in that file.

RESULT frame, 6 bytes, one per window (sw[14] = 0 on the board):
    A5 | window | MAV low 8 | ZCR | status | checksum
    status = bit5 MAV[8], bits4:2 score, bits1:0 state

ENVELOPE frame, 4 bytes, one per sample (sw[14] = 1):
    5A | |y| low 8 | |y| high 2 | checksum

Usage
    pip install pyserial
    python uart_monitor.py --port /dev/tty.usbserial-1420        # macOS
    python uart_monitor.py --port COM5                           # Windows
    python uart_monitor.py --port /dev/ttyUSB0 --csv log.csv      # also write a CSV
    python uart_monitor.py --file capture.bin                    # replay a saved capture

Listing the ports available:
    python -m serial.tools.list_ports
"""

import argparse
import sys

STATE_NAMES = {0: "CALIBRATE", 1: "NORMAL", 2: "CAUTION", 3: "FATIGUE"}

SYNC_RESULT = 0xA5
SYNC_ENV = 0x5A
LEN_RESULT = 6
LEN_ENV = 4

# window length in samples / sampling rate, for the timestamp column
WINDOW_SECONDS = 128 / 200.0


def decode_result(frame):
    """Return a dict for a 6-byte RESULT frame, or None if the checksum fails."""
    win, mav_lo, zcr, status, chk = frame[1], frame[2], frame[3], frame[4], frame[5]
    if chk != (win ^ mav_lo ^ zcr ^ status):
        return None
    return {
        "kind": "result",
        "window": win,
        "mav": mav_lo | ((status >> 5 & 1) << 8),
        "zcr": zcr,
        "score": (status >> 2) & 0x7,
        "state": status & 0x3,
    }


def decode_envelope(frame):
    """Return a dict for a 4-byte ENVELOPE frame, or None if the checksum fails."""
    lo, hi, chk = frame[1], frame[2], frame[3]
    if chk != (lo ^ hi):
        return None
    return {"kind": "envelope", "value": ((hi & 0x3) << 8) | lo}


class FrameParser:
    """Byte-at-a-time parser. Resynchronises on its own if bytes are lost."""

    def __init__(self):
        self.buf = bytearray()
        self.bad = 0

    def feed(self, byte):
        """Push one byte in; yield every complete, checksum-clean frame."""
        out = []
        self.buf.append(byte)

        while self.buf:
            sync = self.buf[0]
            if sync == SYNC_RESULT:
                need, decoder = LEN_RESULT, decode_result
            elif sync == SYNC_ENV:
                need, decoder = LEN_ENV, decode_envelope
            else:
                self.buf.pop(0)          # not a sync byte, slide forward
                self.bad += 1
                continue

            if len(self.buf) < need:
                break                    # wait for the rest of the frame

            got = decoder(bytes(self.buf[:need]))
            if got is None:
                self.buf.pop(0)          # bad checksum: this was not a real frame start
                self.bad += 1
                continue

            del self.buf[:need]
            out.append(got)

        return out


def format_line(rec):
    if rec["kind"] == "result":
        t = rec["window"] * WINDOW_SECONDS
        bar = "#" * rec["score"] + "." * (6 - rec["score"])
        return (f"win {rec['window']:3d}  t={t:6.2f}s  MAV={rec['mav']:3d}  "
                f"ZCR={rec['zcr']:3d}  score={rec['score']} [{bar}]  "
                f"{STATE_NAMES.get(rec['state'], '?')}")
    return f"env {rec['value']:4d}"


def main():
    ap = argparse.ArgumentParser(description="Decode the EMG detector's UART report stream.")
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--port", help="serial port, e.g. /dev/ttyUSB0 or COM5")
    src.add_argument("--file", help="raw byte capture to replay instead of a serial port")
    ap.add_argument("--baud", type=int, default=115200, help="baud rate (default 115200)")
    ap.add_argument("--csv", help="also append decoded RESULT frames to this CSV file")
    ap.add_argument("--quiet", action="store_true", help="only print state changes")
    args = ap.parse_args()

    if args.port:
        try:
            import serial
        except ImportError:
            sys.exit("pyserial is not installed. Run: pip install pyserial")
        stream = serial.Serial(args.port, args.baud, timeout=1)
        print(f"listening on {args.port} at {args.baud} baud, Ctrl-C to stop")

        def read_chunk():
            return stream.read(64)
    else:
        fh = open(args.file, "rb")

        def read_chunk():
            return fh.read(64)

    csv_fh = None
    if args.csv:
        csv_fh = open(args.csv, "w")
        csv_fh.write("window,time_s,mav,zcr,score,state,state_name\n")

    parser = FrameParser()
    frames = 0
    last_state = None

    try:
        while True:
            chunk = read_chunk()
            if not chunk:
                if args.file:
                    break
                continue
            for b in chunk:
                for rec in parser.feed(b):
                    frames += 1
                    if rec["kind"] == "result":
                        if csv_fh:
                            t = rec["window"] * WINDOW_SECONDS
                            csv_fh.write(f"{rec['window']},{t:.2f},{rec['mav']},{rec['zcr']},"
                                         f"{rec['score']},{rec['state']},"
                                         f"{STATE_NAMES.get(rec['state'], '?')}\n")
                            csv_fh.flush()
                        changed = rec["state"] != last_state
                        last_state = rec["state"]
                        if not args.quiet or changed:
                            print(format_line(rec) + ("   <-- state change" if changed else ""))
                    elif not args.quiet:
                        print(format_line(rec))
    except KeyboardInterrupt:
        print()
    finally:
        if csv_fh:
            csv_fh.close()

    print(f"{frames} frame(s) decoded, {parser.bad} byte(s) discarded while resynchronising")


if __name__ == "__main__":
    main()
