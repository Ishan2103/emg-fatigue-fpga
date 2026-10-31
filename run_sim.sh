#!/usr/bin/env bash
# run_sim.sh - compile and run both testbenches with Icarus Verilog, then open the waves in Surfer.
#   ./run_sim.sh          core check against the golden model + top-level smoke test
#   ./run_sim.sh waves    same, then opens tb_emg_core.vcd in Surfer
set -e
cd "$(dirname "$0")"
mkdir -p sim

DEFS=(-DROM_FILE=\"rom/emg_ch5.hex\" -DGOLDEN_FILE=\"rom/golden_ch5.hex\")
RTL_CORE="rtl/emg_core.v rtl/emg_rom_player.v rtl/dc_remove.v rtl/feature_extract.v rtl/fatigue_fsm.v"

echo "== core vs golden model =="
iverilog -g2005 "${DEFS[@]}" -o sim/core.vvp tb/tb_emg_core.v $RTL_CORE
vvp -n sim/core.vvp

echo "== UART transmitter + byte sequencer unit test =="
iverilog -g2005 -o sim/uart_tx.vvp tb/tb_uart_tx.v rtl/uart_tx.v rtl/uart_seq.v
vvp -n sim/uart_tx.vvp

echo "== UART report frames vs golden model =="
iverilog -g2005 "${DEFS[@]}" -o sim/uart_rpt.vvp tb/tb_uart_report.v \
    $RTL_CORE rtl/emg_uart_report.v rtl/uart_tx.v rtl/uart_seq.v
vvp -n sim/uart_rpt.vvp

echo "== AXI4-Lite + AXI4-Stream IP vs golden model (randomised backpressure) =="
iverilog -g2005 "${DEFS[@]}" -o sim/axi.vvp tb/tb_emg_core_axi.v \
    rtl/emg_core_axi.v rtl/axi4lite_csr.v rtl/dc_remove.v rtl/feature_extract.v rtl/fatigue_fsm.v
vvp -n sim/axi.vvp

echo "== top-level smoke test =="
iverilog -g2005 "${DEFS[@]}" -o sim/top.vvp tb/tb_emg_top.v rtl/*.v
vvp -n sim/top.vvp

if [ "$1" = "waves" ]; then
    surfer tb_emg_core.vcd &
fi
