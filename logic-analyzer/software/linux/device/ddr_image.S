/* SPDX-License-Identifier: GPL-2.0-only */
.section .rodata,"a"
.balign 8
.global s9_ddr_pcap_start
.global s9_ddr_pcap_end
s9_ddr_pcap_start:
#ifndef S9_LA_DDR_EXTERNAL_AUDIT
.incbin "ddr.pcap.bin"
#endif
s9_ddr_pcap_end:
.section .note.GNU-stack,"",%progbits
