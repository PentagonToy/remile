#!/usr/bin/env python3
"""Regenerate remile's checked-in EasySymbols asset catalogue."""

import argparse
import hashlib
import json
import os
import shutil
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--cli', type=Path, required=True, help='Path to EasySymbols apps/cli/dist/main.js')
parser.add_argument('--workdir', type=Path, required=True, help='Disposable output directory outside the checkout')
args = parser.parse_args()
workdir = args.workdir.resolve()
if workdir == root or root in workdir.parents:
    parser.error('Use a work directory outside the source checkout.')
workdir.mkdir(parents=True, exist_ok=True)
names = (root / 'design/icons/runtime.txt').read_text().splitlines()
sources = {name: root / f'design/icons/{name}.svg' for name in names}
extras = json.loads((root / 'design/extra-symbols.json').read_text())
if set(sources).intersection(extras):
    raise SystemExit('Extra symbol names must not duplicate the runtime manifest.')
sources.update({name: root / path for name, path in extras.items()})
names = list(sources)
manifest = {
    'version': 1,
    'name': 'RemileSymbols',
    'symbols': [
        {'name': name, 'source': os.path.relpath(sources[name], workdir)}
        for name in names
    ],
}
manifest_path = workdir / 'remile-symbols.json'
manifest_path.write_text(json.dumps(manifest, indent=2) + '\n')
generated = workdir / 'remile-symbols.xcassets'
if generated.exists():
    shutil.rmtree(generated)
generated.mkdir()
(generated / 'Contents.json').write_text(json.dumps({'info': {'author': 'easysymbols', 'version': 1}}, indent=2) + '\n')
variants = {}
for name in names:
    analysis = subprocess.run(
        ['node', str(args.cli.resolve()), 'analyze', str(sources[name]), '--json'],
        check=True, capture_output=True, text=True,
    )
    profile = json.loads(analysis.stdout)['sourceProfile']
    mode = ('all' if profile.get('canGenerateVariants') else
            'approximate-scales' if profile.get('canGenerateApproximateScaleVariants') else 'authored')
    variants[name] = mode
    subprocess.run([
        'node', str(args.cli.resolve()), 'convert', str(sources[name]), '--name', name,
        '--format', 'symbolset', '--output', str(generated / f'{name}.symbolset'),
        '--variants', mode, '--padding', '0.02', '--background', 'keep',
    ], check=True)
if {path.name.removesuffix('.symbolset') for path in generated.glob('*.symbolset')} != set(names):
    raise SystemExit('Generated asset names do not match the runtime manifest.')
def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


symbols = {
    name: {
        'source': digest(sources[name]),
        'asset': digest(generated / f'{name}.symbolset/{name}.svg'),
        'variants': variants[name],
    }
    for name in names
}
destination = root / 'design/RemileSymbols.xcassets'
if destination.exists():
    shutil.rmtree(destination)
shutil.copytree(generated, destination)
(root / 'design/RemileSymbols.lock.json').write_text(
    json.dumps({'generator': 'EasySymbols 0.1.0', 'padding': 0.02, 'symbols': symbols}, indent=2) + '\n'
)
