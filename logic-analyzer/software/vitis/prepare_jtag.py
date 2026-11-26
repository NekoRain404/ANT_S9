#!/usr/bin/env python3
"""Package matching local artifacts without accessing a board."""
import argparse
from hashlib import sha256
from io import BytesIO
import os
from pathlib import Path
import tempfile
from zipfile import ZipFile


def prepare(parent):
    here = Path(__file__).resolve().parent
    xsa = here.parents[1] / 'hardware/vivado/ant_s9_logic_analyzer_test.xsa'
    workspace = Path(os.environ.get('S9_LA_VITIS_WORKSPACE', here / 'workspace'))
    elf = (workspace / 's9_la_smoke/build/s9_la_smoke.elf').read_bytes()
    if not elf.startswith(b'\x7fELF\x01\x01') or elf[18:20] != b'\x28\x00':
        raise ValueError('Smoke program is not a 32-bit little-endian ARM ELF')
    digest, name = (workspace / 'analyzer-xsa.sha256').read_text().split()
    xsa_bytes = xsa.read_bytes()
    if digest != sha256(xsa_bytes).hexdigest() or name != xsa.name:
        raise ValueError('Vitis workspace does not match the internal-test XSA; rebuild it')
    with ZipFile(BytesIO(xsa_bytes)) as handoff:
        files = {name: handoff.read(name) for name in ('ant_s9_logic_analyzer_test.bit', 'ps7_init.tcl')}
    files['s9_la_smoke.elf'] = elf
    files['input-xsa.sha256'] = f'{digest}  {name}\n'.encode()
    parent.mkdir(parents=True, exist_ok=True)
    bundle = Path(tempfile.mkdtemp(prefix='jtag-smoke-', dir=parent))
    for name, data in files.items():
        (bundle / name).write_bytes(data)
    (bundle / 'SHA256SUMS').write_text(''.join(f'{sha256(data).hexdigest()}  {name}\n'
                                            for name, data in files.items()))
    return bundle


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-root', type=Path, default=Path('build/logic-analyzer'))
    args = parser.parse_args()
    print(prepare(args.output_root))
