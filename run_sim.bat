@echo off
REM run_sim.bat - Windows version of run_sim.sh (needs iverilog/vvp on PATH; Surfer optional)
cd /d "%~dp0"
if not exist sim mkdir sim
set DEFS=-DROM_FILE=\"rom/emg_ch5.hex\" -DGOLDEN_FILE=\"rom/golden_ch5.hex\"
set RTL_CORE=rtl\emg_core.v rtl\emg_rom_player.v rtl\dc_remove.v rtl\feature_extract.v rtl\fatigue_fsm.v

echo == core vs golden model ==
iverilog -g2005 %DEFS% -o sim\core.vvp tb\tb_emg_core.v %RTL_CORE% || exit /b 1
vvp -n sim\core.vvp

echo == UART transmitter + byte sequencer unit test ==
iverilog -g2005 -o sim\uart_tx.vvp tb\tb_uart_tx.v rtl\uart_tx.v rtl\uart_seq.v || exit /b 1
vvp -n sim\uart_tx.vvp

echo == UART report frames vs golden model ==
iverilog -g2005 %DEFS% -o sim\uart_rpt.vvp tb\tb_uart_report.v %RTL_CORE% rtl\emg_uart_report.v rtl\uart_tx.v rtl\uart_seq.v || exit /b 1
vvp -n sim\uart_rpt.vvp

echo == AXI4-Lite + AXI4-Stream IP vs golden model (randomised backpressure) ==
iverilog -g2005 %DEFS% -o sim\axi.vvp tb\tb_emg_core_axi.v rtl\emg_core_axi.v rtl\axi4lite_csr.v rtl\dc_remove.v rtl\feature_extract.v rtl\fatigue_fsm.v || exit /b 1
vvp -n sim\axi.vvp

echo == top-level smoke test ==
iverilog -g2005 %DEFS% -o sim\top.vvp tb\tb_emg_top.v rtl\emg_rom_player.v rtl\dc_remove.v rtl\feature_extract.v rtl\fatigue_fsm.v rtl\emg_core.v rtl\io_helpers.v rtl\emg_uart_report.v rtl\uart_tx.v rtl\uart_seq.v rtl\emg_top.v || exit /b 1
vvp -n sim\top.vvp

if "%1"=="waves" start surfer tb_emg_core.vcd
