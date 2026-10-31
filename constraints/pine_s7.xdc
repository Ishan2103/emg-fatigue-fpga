## pine_s7.xdc - constraints for emg_top on the Pine S7 (XC7S15FTGB196-1, 100 MHz clock).
##
## Pins are taken from the manufacturer's "PINE S7 MASTER.xdc"
## (github.com/fpgatechsolution/PINE-S7). Port names are ours; the vendor signal name is in the comment.
##
## Board facts used by the design (from the vendor's example projects):
##   push buttons active-low | 7-segment segments + digit selects active-low | buzzer is an ACTIVE buzzer
##   silkscreen SW1..SW16 / LED1..LED16 = our sw[0..15] / led[0..15] (vendor SLIDE_SW[0..15], LED[0..15])
##   silkscreen K1..K4 = vendor KEY_0..KEY_3 (we use KEY_0 as reset)  <- verify K1 resets on the board
##   DIS1 = leftmost digit -> an[3];  DIS4 = rightmost digit -> an[0]

## ---------------- clock (100 MHz) ----------------
set_property -dict { PACKAGE_PIN G11 IOSTANDARD LVCMOS33 } [get_ports clk]
create_clock -add -name sys_clk_pin -period 10.00 -waveform {0 5} [get_ports clk]

## ---------------- reset button (KEY_0, active-low) ----------------
set_property -dict { PACKAGE_PIN B5  IOSTANDARD LVCMOS33 } [get_ports btn_rst]

## ---------------- slide switches (sw[1:0] = speed, sw[15] = mute) ----------------
set_property -dict { PACKAGE_PIN A5  IOSTANDARD LVCMOS33 } [get_ports {sw[0]}]
set_property -dict { PACKAGE_PIN B6  IOSTANDARD LVCMOS33 } [get_ports {sw[1]}]
set_property -dict { PACKAGE_PIN F4  IOSTANDARD LVCMOS33 } [get_ports {sw[2]}]
set_property -dict { PACKAGE_PIN C3  IOSTANDARD LVCMOS33 } [get_ports {sw[3]}]
set_property -dict { PACKAGE_PIN C4  IOSTANDARD LVCMOS33 } [get_ports {sw[4]}]
set_property -dict { PACKAGE_PIN A10 IOSTANDARD LVCMOS33 } [get_ports {sw[5]}]
set_property -dict { PACKAGE_PIN B13 IOSTANDARD LVCMOS33 } [get_ports {sw[6]}]
set_property -dict { PACKAGE_PIN C14 IOSTANDARD LVCMOS33 } [get_ports {sw[7]}]
set_property -dict { PACKAGE_PIN D13 IOSTANDARD LVCMOS33 } [get_ports {sw[8]}]
set_property -dict { PACKAGE_PIN F14 IOSTANDARD LVCMOS33 } [get_ports {sw[9]}]
set_property -dict { PACKAGE_PIN G14 IOSTANDARD LVCMOS33 } [get_ports {sw[10]}]
set_property -dict { PACKAGE_PIN H13 IOSTANDARD LVCMOS33 } [get_ports {sw[11]}]
set_property -dict { PACKAGE_PIN D12 IOSTANDARD LVCMOS33 } [get_ports {sw[12]}]
set_property -dict { PACKAGE_PIN E12 IOSTANDARD LVCMOS33 } [get_ports {sw[13]}]
set_property -dict { PACKAGE_PIN F11 IOSTANDARD LVCMOS33 } [get_ports {sw[14]}]
set_property -dict { PACKAGE_PIN H11 IOSTANDARD LVCMOS33 } [get_ports {sw[15]}]

## ---------------- LEDs ----------------
set_property -dict { PACKAGE_PIN F3  IOSTANDARD LVCMOS33 } [get_ports {led[0]}]
set_property -dict { PACKAGE_PIN E4  IOSTANDARD LVCMOS33 } [get_ports {led[1]}]
set_property -dict { PACKAGE_PIN D3  IOSTANDARD LVCMOS33 } [get_ports {led[2]}]
set_property -dict { PACKAGE_PIN D4  IOSTANDARD LVCMOS33 } [get_ports {led[3]}]
set_property -dict { PACKAGE_PIN C5  IOSTANDARD LVCMOS33 } [get_ports {led[4]}]
set_property -dict { PACKAGE_PIN A12 IOSTANDARD LVCMOS33 } [get_ports {led[5]}]
set_property -dict { PACKAGE_PIN A13 IOSTANDARD LVCMOS33 } [get_ports {led[6]}]
set_property -dict { PACKAGE_PIN B14 IOSTANDARD LVCMOS33 } [get_ports {led[7]}]
set_property -dict { PACKAGE_PIN D14 IOSTANDARD LVCMOS33 } [get_ports {led[8]}]
set_property -dict { PACKAGE_PIN E13 IOSTANDARD LVCMOS33 } [get_ports {led[9]}]
set_property -dict { PACKAGE_PIN F13 IOSTANDARD LVCMOS33 } [get_ports {led[10]}]
set_property -dict { PACKAGE_PIN H14 IOSTANDARD LVCMOS33 } [get_ports {led[11]}]
set_property -dict { PACKAGE_PIN J14 IOSTANDARD LVCMOS33 } [get_ports {led[12]}]
set_property -dict { PACKAGE_PIN C12 IOSTANDARD LVCMOS33 } [get_ports {led[13]}]
set_property -dict { PACKAGE_PIN E11 IOSTANDARD LVCMOS33 } [get_ports {led[14]}]
set_property -dict { PACKAGE_PIN F12 IOSTANDARD LVCMOS33 } [get_ports {led[15]}]

## ---------------- 7-segment: seg[0..6] = a..g, dp, an[0..3] = DIS4 (rightmost) .. DIS1 (leftmost) ----------------
set_property -dict { PACKAGE_PIN G4  IOSTANDARD LVCMOS33 } [get_ports {seg[0]}]   ;# SIG_A
set_property -dict { PACKAGE_PIN H3  IOSTANDARD LVCMOS33 } [get_ports {seg[1]}]   ;# SIG_B
set_property -dict { PACKAGE_PIN J3  IOSTANDARD LVCMOS33 } [get_ports {seg[2]}]   ;# SIG_C
set_property -dict { PACKAGE_PIN L3  IOSTANDARD LVCMOS33 } [get_ports {seg[3]}]   ;# SIG_D
set_property -dict { PACKAGE_PIN K3  IOSTANDARD LVCMOS33 } [get_ports {seg[4]}]   ;# SIG_E
set_property -dict { PACKAGE_PIN H4  IOSTANDARD LVCMOS33 } [get_ports {seg[5]}]   ;# SIG_F
set_property -dict { PACKAGE_PIN J4  IOSTANDARD LVCMOS33 } [get_ports {seg[6]}]   ;# SIG_G
set_property -dict { PACKAGE_PIN K4  IOSTANDARD LVCMOS33 } [get_ports dp]         ;# SIG_PD (decimal point)
set_property -dict { PACKAGE_PIN G1  IOSTANDARD LVCMOS33 } [get_ports {an[0]}]    ;# SEL_DISP4 (rightmost)
set_property -dict { PACKAGE_PIN F1  IOSTANDARD LVCMOS33 } [get_ports {an[1]}]    ;# SEL_DISP3
set_property -dict { PACKAGE_PIN H2  IOSTANDARD LVCMOS33 } [get_ports {an[2]}]    ;# SEL_DISP2
set_property -dict { PACKAGE_PIN H1  IOSTANDARD LVCMOS33 } [get_ports {an[3]}]    ;# SEL_DISP1 (leftmost)

## ---------------- buzzer (active buzzer) ----------------
set_property -dict { PACKAGE_PIN P3  IOSTANDARD LVCMOS33 } [get_ports buzzer_out]

## ---------------- UART transmit pin ----------------
## uart_tx_pin carries the 8N1 report stream (115200 baud by default, set by the UART_BAUD
## parameter on emg_top). It needs ONE free output pin on the board's expansion header.
##
## PICK THE PIN YOURSELF - it is the only line in this file that is not verified against the
## vendor master XDC. In Vivado open the vendor "PINE S7 MASTER.xdc", find the expansion /
## PMOD / GPIO header section (the board brings out 24 header I/O), choose a pin that this
## file does not already use, then uncomment the line below and put that pin in.
##
## Until you do, Vivado's unconstrained-I/O check (UCIO-1) blocks bitstream generation and
## names uart_tx_pin in the error, so you cannot forget by accident.
##
# set_property -dict { PACKAGE_PIN <FILL IN> IOSTANDARD LVCMOS33 } [get_ports uart_tx_pin]
##
## Wiring to a PC: pin -> RX of a 3.3 V USB-serial adapter (CP2102, FT232, CH340), and the
## board ground -> adapter ground. Do not connect the adapter's 5 V or its TX. The FPGA pin
## is 3.3 V LVCMOS, so use a 3.3 V adapter, not a 5 V one.

## ---------------- configuration ----------------
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
