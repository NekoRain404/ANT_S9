/* SPDX-License-Identifier: GPL-2.0 */
.section .rodata,"a"
.balign 8
.global s9_la_pcap_start
.global s9_la_pcap_end
s9_la_pcap_start:
.incbin "counter.pcap.bin"
s9_la_pcap_end:
.section .note.GNU-stack,"",%progbits
