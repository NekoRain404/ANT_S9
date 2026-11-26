"""Check the generated Vivado handoffs against the software ABI."""
from hashlib import sha256
from pathlib import Path
import re
import xml.etree.ElementTree as ET
from zipfile import ZipFile

project = Path(__file__).resolve().parents[1]
abi = (project / 'software/common/la_mmio.h').read_text()
regs = ('ARM', 'DIVIDER', 'LENGTH', 'PRETRIGGER', 'CHANNEL_MASK',
        'TRIGGER_MASK', 'TRIGGER_VALUE', 'STATUS', 'FIFO_BASE')


def define(name):
    return int(re.search(r'^#define LA_' + name + r'\s+(\w+)u$', abi, re.M)[1], 0)


for internal in (False, True):
    suffix = '_test' if internal else ''
    path = project / f'hardware/vivado/ant_s9_logic_analyzer{suffix}.xsa'
    with ZipFile(path) as xsa:
        assert xsa.testzip() is None, path
        assert any(n.endswith('.bit') for n in xsa.namelist()) == internal, path
        root = ET.fromstring(xsa.read('system.hwh'))
    device = root.find('SYSTEMINFO')
    assert device is not None and device.get('DEVICE') == '7z010', path
    assert device.get('PACKAGE') == 'clg400' and device.get('SPEEDGRADE') == '-1', path
    capture = root.find(".//MODULE[@INSTANCE='capture']")
    assert int(capture.find(".//PARAMETER[@NAME='INTERNAL_TEST']").get('VALUE')) == internal
    assert int(capture.find(".//PARAMETER[@NAME='DEPTH']").get('VALUE')) == define('MAX_SAMPLES')
    assert int(capture.find(".//PORT[@NAME='clk']").get('CLKFREQUENCY')) == define('CLOCK_HZ')
    assert bool(root.findall(".//EXTERNALPORTS/PORT[@NAME='capture_inputs']")) != internal
    fifo = root.find(".//MODULE[@INSTANCE='capture_fifo']")
    assert int(fifo.find(".//PARAMETER[@NAME='C_RX_FIFO_DEPTH']").get('VALUE')) > define('MAX_SAMPLES')
    for parameter in ('C_USE_RX_CUT_THROUGH', 'C_DATA_INTERFACE_TYPE'):
        assert fifo.find(f".//PARAMETER[@NAME='{parameter}']").get('VALUE') == '0'
    reset = root.find(".//MODULE[@INSTANCE='axi_ic']//PORT[@NAME='S00_ARESETN']")
    assert reset.find(".//CONNECTION[@INSTANCE='reset_axi'][@PORT='interconnect_aresetn']") is not None
    ext_reset = root.find(".//MODULE[@INSTANCE='reset_axi']//PORT[@NAME='ext_reset_in']")
    assert ext_reset.get('POLARITY') == 'ACTIVE_LOW'
    assert ext_reset.find(".//CONNECTION[@INSTANCE='ps7'][@PORT='FCLK_RESET0_N']") is not None
    # A valid address map does not prevent a hard GP0 stall if the fabric
    # is held continually in reset. Check tie-off levels against actual IP
    # parameters exported by Vivado, not the instance names.
    reset_module = root.find(".//MODULE[@INSTANCE='reset_axi']")
    aux_active = int(reset_module.find(".//PARAMETER[@NAME='C_AUX_RESET_HIGH']").get('VALUE'))
    for port, inactive in (('aux_reset_in', 1 - aux_active), ('mb_debug_sys_rst', 0),
                           ('dcm_locked', 1)):
        link = reset_module.find(f".//PORT[@NAME='{port}']//CONNECTION[@PORT='dout']")
        assert link is not None, port
        constant = root.find(f".//MODULE[@INSTANCE='{link.get('INSTANCE')}']")
        value = int(constant.find(".//PARAMETER[@NAME='CONST_VAL']").get('VALUE'), 0)
        assert value == inactive, (path, port, value, inactive)
    for reg in regs:
        inst = 'capture_fifo' if reg == 'FIFO_BASE' else 'gpio_' + reg.lower()
        region = root.find(f".//MEMRANGE[@INSTANCE='{inst}'][@MASTERBUSINTERFACE='M_AXI_GP0']")
        start, end = (int(region.get(k), 16) for k in ('BASEVALUE', 'HIGHVALUE'))
        assert start == define(reg), (inst, hex(start))
        assert end - start + 1 == (65536 if reg == 'FIFO_BASE' else 4096), inst
    print(f'PASS: {path.name} {sha256(path.read_bytes()).hexdigest()}')
