# Explicit optional PL profile. Never used by autoboot.
if part uuid mmc 0:2 s9root && fatload mmc 0:1 0x08000000 s9_pl.bit && fpga loadb 0 0x08000000 ${filesize} && fatload mmc 0:1 0x02000000 zImage && fatload mmc 0:1 0x01f00000 antminer-s9-512-pl.dtb; then
    setenv bootargs console=ttyPS0,115200n8 root=PARTUUID=${s9root} rootwait rw
    bootz 0x02000000 - 0x01f00000
fi
echo 'S9 PL boot failed: check bitstream, DTB and SD files'
false
