# build.tcl - create the Vivado project, synthesise, implement and write the bitstream.
# Run from the project root:   vivado -mode batch -source vivado/build.tcl
# (or in the Vivado Tcl console: cd <project root>; source vivado/build.tcl)
#
# CHECK the part number against the chip / manual. The chip reads XC7S15; the package and
# speed grade here (ftgb196, -1) are a best guess from the photo.
set part   xc7s15ftgb196-1
set proj   emg_fatigue
set outdir vivado/build

create_project $proj $outdir -part $part -force
add_files [glob rtl/*.v]
add_files rom/emg_ch5.hex                   ;# $readmemh finds it because it is a project file
add_files -fileset constrs_1 constraints/pine_s7.xdc
set_property top emg_top [current_fileset]

# simulation set (optional, for running the testbench inside Vivado)
add_files -fileset sim_1 [list tb/tb_emg_core.v rom/golden_ch5.hex]
set_property top tb_emg_core [get_filesets sim_1]

launch_runs synth_1 -jobs 4
wait_on_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

open_run impl_1
report_utilization    -file $outdir/utilization.rpt
report_timing_summary -file $outdir/timing.rpt
puts "Bitstream: $outdir/$proj.runs/impl_1/emg_top.bit"
puts "Reports  : $outdir/utilization.rpt, $outdir/timing.rpt"
