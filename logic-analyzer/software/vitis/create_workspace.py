"""Build the native standalone Vitis workspace; does not connect to hardware."""
from hashlib import sha256
from pathlib import Path
from zipfile import ZipFile
import os
import vitis

here = Path(__file__).resolve().parent
xsa = here.parents[1] / 'hardware/vivado/ant_s9_logic_analyzer_test.xsa'
workspace = Path(os.environ.get('S9_LA_VITIS_WORKSPACE', here / 'workspace')).resolve()
if workspace.exists() and any(workspace.iterdir()):
    raise RuntimeError(f'Choose an empty workspace (S9_LA_VITIS_WORKSPACE): {workspace}')
with ZipFile(xsa) as handoff:
    if not any(n.endswith('.bit') for n in handoff.namelist()):
        raise RuntimeError('Build the internal-counter Vivado variant with implementation first')

client = vitis.create_client()
try:
    client.set_workspace(str(workspace))
    platform = client.create_platform_component(
        name='s9_la_test_platform', hw_design=str(xsa), cpu='ps7_cortexa9_0',
        os='standalone', domain_name='standalone_a9_0', no_boot_bsp=True,
    )
    platform.build()
    xpfm = client.find_platform_in_repos('s9_la_test_platform')
    app = client.create_app_component(
        name='s9_la_smoke', platform=xpfm, domain='standalone_a9_0',
    )
    app.import_files(from_loc=str(here / 'src'), files=['smoke.c'])
    app.import_files(from_loc=str(here.parent / 'common'), files=['la_mmio.c', 'la_mmio.h'])
    app.build()
    elf = workspace / 's9_la_smoke/build/s9_la_smoke.elf'
    if not elf.is_file():
        raise RuntimeError('Vitis did not create the expected ELF: ' + str(elf))
    (workspace / 'analyzer-xsa.sha256').write_text(f'{sha256(xsa.read_bytes()).hexdigest()}  {xsa.name}\n')
    print(f'Vitis smoke ELF: {elf}')
finally:
    vitis.dispose()
