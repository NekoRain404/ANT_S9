"""Audit the independent Vivado DDR handoff before importing it to Vitis."""
import argparse
from hashlib import sha256
from pathlib import Path
import xml.etree.ElementTree as ET
from zipfile import ZipFile


def verify_hwh(raw, hp_width=64, *, external=False):
    assert not external or hp_width == 32, "only external HP32 supported"
    root = ET.fromstring(raw)
    system = root.find('SYSTEMINFO')
    assert [system.get(k) for k in ('NAME', 'DEVICE', 'PACKAGE', 'SPEEDGRADE')] == [
        'ddr_system', '7z010', 'clg400', '-1',
    ]
    def module(name):
        return root.find(f"./MODULES/MODULE[@INSTANCE='{name}']")

    def param(inst, key):
        return module(inst).find(f"./PARAMETERS/PARAMETER[@NAME='{key}']").get('VALUE')

    def port(inst, name):
        return module(inst).find(f"./PORTS/PORT[@NAME='{name}']")

    def connected(inst, pin, peer, peer_pin):
        return port(inst, pin).find(f".//CONNECTION[@INSTANCE='{peer}'][@PORT='{peer_pin}']") is not None

    def bus(inst, name):
        return module(inst).find(f"./BUSINTERFACES/BUSINTERFACE[@NAME='{name}']")

    ports = root.findall('./EXTERNALPORTS/PORT')
    data_ports = {p.get('NAME'): p for p in ports if p.get('NAME') in ('ext_osc', 'ext_data')}
    assert len(ports) == (23 if external else 21)
    assert len(data_ports) == (2 if external else 0)
    for p in ports:
        name = p.get('NAME')
        peers = [(c.get('INSTANCE'), c.get('PORT')) for c in p.findall('.//CONNECTION')]
        if name in data_ports:
            assert p.get('DIR') == 'I' and peers == [('capture', name)], name
            expected_width = ('31', '0') if name == 'ext_data' else (None, None)
            assert (p.get('LEFT'), p.get('RIGHT')) == expected_width, name
        else:
            assert [inst for inst, _ in peers] == ['ps7'], name
    module_name = 'la_external_capture_bd' if external else 'la_ddr_capture_bd'
    assert module('capture').get('MODTYPE') == module_name and module('capture_fifo') is None
    if external:
        assert module('gpio_divider') is None
        assert connected('capture', 'metadata', 'gpio_meta', 'gpio_io_i')
        assert int(param('gpio_meta', 'C_ALL_INPUTS'), 0) == 1
        assert int(param('gpio_meta', 'C_GPIO_WIDTH'), 0) == 32

    expected_dma = {
        'c_include_sg': 0, 'c_include_mm2s': 0, 'c_include_s2mm': 1, 'c_micro_dma': 0,
        'c_addr_width': 32, 'c_sg_length_width': 16, 'c_include_s2mm_dre': 0,
        'c_s2mm_burst_size': 16, 'c_sg_include_stscntrl_strm': 0,
        'c_m_axi_s2mm_data_width': 64, 'c_s_axis_s2mm_tdata_width': 64,
    }
    assert module('dma').get('MODTYPE') == 'axi_dma'
    for key, value in expected_dma.items():
        assert int(param('dma', key)) == value, key
    assert bus('capture', 'M_AXIS').get('BUSNAME') == bus('dma', 'S_AXIS_S2MM').get('BUSNAME')
    for signal in ('tdata', 'tkeep', 'tvalid', 'tready', 'tlast'):
        assert connected('capture', f'm_axis_{signal}', 'dma', f's_axis_s2mm_{signal}'), signal
    for m, mp, s, sp, width in (('dma', 'M_AXI_S2MM', 'hp', 'S00_AXI', 64),
                                 ('hp', 'M00_AXI', 'ps7', 'S_AXI_HP0', hp_width)):
        src, dst = bus(m, mp), bus(s, sp)
        assert src.get('BUSNAME') == dst.get('BUSNAME'), (m, mp, s, sp)
        assert src.get('DATAWIDTH') == dst.get('DATAWIDTH') == str(width), (m, mp, s, sp, width)
    assert bus('gp', 'M07_AXI').get('BUSNAME') == bus('dma', 'S_AXI_LITE').get('BUSNAME')

    for index, inst in enumerate(('gpio_cmd', 'gpio_meta' if external else 'gpio_divider', 'gpio_window', 'gpio_channel',
                                  'gpio_tmask', 'gpio_tvalue', 'gpio_status', 'dma')):
        ranges = module('ps7').findall(f".//MEMRANGE[@INSTANCE='{inst}'][@MASTERBUSINTERFACE='M_AXI_GP0']")
        low = 0x43D00000 + index * 0x10000
        assert len(ranges) == 1 and int(ranges[0].get('BASEVALUE'), 16) == low, inst
        assert int(ranges[0].get('HIGHVALUE'), 16) == low + (0xFFFF if inst == 'dma' else 0xFFF), inst
    ranges = module('dma').findall('.//MEMRANGE')
    assert len(ranges) == 1, 'only DDR may be mapped to S2MM'
    mem = ranges[0]
    assert [mem.get(k) for k in ('INSTANCE', 'ADDRESSBLOCK', 'MASTERBUSINTERFACE', 'SLAVEBUSINTERFACE')] == [
        'ps7', 'HP0_DDR_LOWOCM', 'M_AXI_S2MM', 'S_AXI_HP0',
    ]
    assert [int(mem.get(k), 16) for k in ('BASEVALUE', 'HIGHVALUE')] == [0, 0x1FFFFFFF]

    source_clk = port('ps7', 'FCLK_CLK0')
    assert source_clk.get('CLKFREQUENCY') == '50000000'
    for inst, clk in (('ps7', 'S_AXI_HP0_ACLK'), ('ps7', 'M_AXI_GP0_ACLK'), ('capture', 'clk'),
                      ('dma', 'm_axi_s2mm_aclk'), ('dma', 's_axi_lite_aclk'), ('hp', 'M00_ACLK'),
                      ('hp', 'S00_ACLK'), ('reset_axi', 'slowest_sync_clk')):
        assert port(inst, clk).get('SIGNAME') == source_clk.get('SIGNAME'), (inst, clk)
    assert connected('reset_axi', 'ext_reset_in', 'ps7', 'FCLK_RESET0_N')
    assert port('reset_axi', 'ext_reset_in').get('POLARITY') == 'ACTIVE_LOW'
    assert port('reset_axi', 'aux_reset_in').get('POLARITY') == 'ACTIVE_LOW'
    for pin, value in (('aux_reset_in', 1), ('dcm_locked', 1), ('mb_debug_sys_rst', 0)):
        peer = port('reset_axi', pin).find(".//CONNECTION[@PORT='dout']").get('INSTANCE')
        assert int(param(peer, 'CONST_VAL'), 0) == value, pin
    for inst, reset, source in (('capture', 'resetn', 'peripheral_aresetn'),
                                ('dma', 'axi_resetn', 'peripheral_aresetn'),
                                ('gp', 'S00_ARESETN', 'interconnect_aresetn'),
                                ('hp', 'M00_ARESETN', 'interconnect_aresetn')):
        assert connected(inst, reset, 'reset_axi', source), (inst, reset)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--hp-width', type=int, choices=(32, 64), default=64)
    parser.add_argument('--external', action='store_true', help='verify the separate external HP32 handoff')
    parser.add_argument('--xsa', type=Path, help='override handoff path (expected width still enforced)')
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[1]
    suffix = '_hp32' if args.hp_width == 32 else ''
    name = 'ant_s9_logic_analyzer_external_hp32' if args.external else f'ant_s9_logic_analyzer_ddr{suffix}'
    path = args.xsa or project / f'hardware/vivado/{name}.xsa'
    with ZipFile(path) as xsa:
        assert xsa.testzip() is None and not any(n.endswith('.bit') for n in xsa.namelist()), path
        verify_hwh(xsa.read('ddr_system.hwh'), args.hp_width, external=args.external)
    print(f'PASS: {path.name} {sha256(path.read_bytes()).hexdigest()}')
