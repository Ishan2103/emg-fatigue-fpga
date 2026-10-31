#!/usr/bin/env bash
# lint.sh - static checks on the RTL with Verilator.
#
#   brew install verilator      (macOS)      sudo apt install verilator   (Linux)
#   ./lint.sh
#
# Verilator parses as SystemVerilog, which is stricter than the Icarus -g2005 flow and
# catches things a simulator never will. It already found two real issues in this design:
#   - a signal named 'cross', which is a reserved covergroup keyword in SystemVerilog
#   - the BASELINE register concatenating to 31 bits instead of 32
#
# Waivers, each deliberate rather than convenient:
#   DECLFILENAME   io_helpers.v and emg_core_axi.v hold several small related modules
#   WIDTHEXPAND    adding a narrow value to a wider accumulator zero-extends on purpose;
#                  every such site is a deliberate widening, and the widths are documented
#                  in the headers. Truncation (WIDTHTRUNC) is NOT waived, because narrowing
#                  silently is how real bugs get in.
#   UNUSEDSIGNAL   the smoothing stage computes a sum and then uses only sum[N:2]; the low
#                  bits are the fractional part being discarded by the >>2
#   UNUSEDPARAM    emg_rom_player still takes INIT_FILE so existing instantiations keep
#                  working, but the recording is embedded in the module now
set -e
cd "$(dirname "$0")"

RTL_IP="rtl/emg_core_axi.v rtl/axi4lite_csr.v rtl/dc_remove.v rtl/feature_extract.v rtl/fatigue_fsm.v"
WAIVERS="-Wno-DECLFILENAME -Wno-WIDTHEXPAND -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM"

# PROCASSINIT fires on emg_top's power-on reset counter, which is initialised at its
# declaration on purpose: on Spartan-7 that becomes the flip-flop's INIT value, loaded at
# configuration, which is what lets the board start in reset without K1 being pressed.
# Waived for the board top only. The IP is NOT given this waiver, because it takes rst as an
# input and has no initialisers anywhere - if that ever changes, lint should say so.
# The warning did not exist before Verilator ~5.03x, so only add it when this build knows it.
if verilator -Wno-PROCASSINIT --lint-only /dev/null 2>&1 | grep -q "Unknown warning"; then
    BOARD_ONLY=""
else
    BOARD_ONLY="-Wno-PROCASSINIT"
fi

echo "== lint: emg_core_axi (the AXI IP) =="
verilator --lint-only -Wall $WAIVERS --top-module emg_core_axi $RTL_IP
echo "   clean"

echo "== lint: emg_top (the board design) =="
verilator --lint-only -Wall $WAIVERS $BOARD_ONLY --top-module emg_top \
    rtl/emg_top.v rtl/emg_core.v rtl/emg_rom_player.v rtl/dc_remove.v rtl/feature_extract.v \
    rtl/fatigue_fsm.v rtl/io_helpers.v rtl/emg_uart_report.v rtl/uart_tx.v rtl/uart_seq.v
echo "   clean"

echo
echo "lint clean. Note WIDTHTRUNC is deliberately not waived."
