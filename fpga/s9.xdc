# S9_SCH.pdf sheets 5/6: Y2/R49, bank 35; Y3/R51, bank 34. Both VCCO = 3.3 V.
set_property -dict {PACKAGE_PIN K17 IOSTANDARD LVCMOS33} [get_ports osc_y2]
set_property -dict {PACKAGE_PIN P19 IOSTANDARD LVCMOS33} [get_ports osc_y3]
create_clock -name osc_y2 -period 10.000 [get_ports osc_y2]
create_clock -name osc_y3 -period 10.000 [get_ports osc_y3]
