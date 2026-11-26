"""Build the separate DDR platform and BSP for inspection, with no target access."""
from hashlib import sha256
import os
from pathlib import Path
from zipfile import ZipFile

import vitis
import sys

here = Path(__file__).resolve().parent
variant = os.environ.get('S9_LA_DDR_VARIANT', 'hp64')
variants = {
    'hp64': ('ant_s9_logic_analyzer_ddr', 'workspace-ddr', 's9_la_ddr_platform', 64),
    'hp32': ('ant_s9_logic_analyzer_ddr_hp32', 'workspace-ddr-hp32', 's9_la_ddr_hp32_platform', 32),
    'external-hp32': ('ant_s9_logic_analyzer_external_hp32', 'workspace-external-hp32',
                      's9_la_external_hp32_platform', 32),
}
if variant not in variants:
    raise RuntimeError(f'S9_LA_DDR_VARIANT must be one of: {", ".join(variants)}')
xsa_stem, workspace_name, name, hp_width = variants[variant]
xsa = here.parents[1] / 'hardware/vivado' / f'{xsa_stem}.xsa'
workspace = Path(os.environ.get('S9_LA_DDR_VITIS_WORKSPACE', here / workspace_name)).resolve()
if workspace.exists() and any(workspace.iterdir()):
    raise RuntimeError(f'Choose an empty DDR Vitis workspace: {workspace}')
sys.path.insert(0, str(here.parents[1] / 'tests'))
from verify_ddr_xsa import verify_hwh

with ZipFile(xsa) as handoff:
    if handoff.testzip() is not None or 'ddr_system.hwh' not in handoff.namelist():
        raise RuntimeError('Rebuild the DDR Vivado handoff')
    if any(n.endswith('.bit') for n in handoff.namelist()):
        raise RuntimeError('Expected the offline DDR handoff without a bitstream')
    verify_hwh(handoff.read('ddr_system.hwh'), hp_width, external=(variant == 'external-hp32'))

client = vitis.create_client()
try:
    client.set_workspace(str(workspace))
    platform = client.create_platform_component(
        name=name, hw_design=str(xsa), cpu='ps7_cortexa9_0',
        os='standalone', domain_name='standalone_a9_0', no_boot_bsp=True,
    )
    platform.build()
    export = workspace / name / 'export' / name
    xpfm = export / f'{name}.xpfm'
    dma_header = export / 'sw/standalone_a9_0/include/xaxidma.h'
    if not xpfm.is_file() or not dma_header.is_file():
        raise RuntimeError('Vitis did not export both the platform and AXI DMA BSP')
    (workspace / 'ddr-xsa.sha256').write_text(
        f'{sha256(xsa.read_bytes()).hexdigest()}  {xsa.name}\n', encoding='ascii',
    )
    print(f'PASS: offline DDR Vitis platform {xpfm}')
finally:
    vitis.dispose()
