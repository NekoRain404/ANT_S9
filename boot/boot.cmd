# SD, base PS-only profile. No fallback to NAND or automatic FPGA load.
setenv s9dt antminer-s9-512.dtb
if part uuid mmc 0:2 s9root && fatload mmc 0:1 0x02000000 zImage && fatload mmc 0:1 0x01f00000 ${s9dt}; then
    setenv bootargs console=ttyPS0,115200n8 root=PARTUUID=${s9root} rootwait rw
    bootz 0x02000000 - 0x01f00000
fi
echo 'S9 boot failed: check SD partitions and files'
false
