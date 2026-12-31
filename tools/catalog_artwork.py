#!/usr/bin/env python3
"""Export the source artwork catalogue and system-symbol names; no symbol extraction."""
import argparse
import hashlib
import json
import re
import xml.etree.ElementTree as ET
from pathlib import Path

root = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--check', action='store_true', help='Verify the maintained catalogues without writing')
args = parser.parse_args()
art = root / 'others'
assets = []
scenes = art / 'brand' / 'scenes'
for path in sorted([*art.rglob('*.svg'), *scenes.glob('*.jpg'), *scenes.glob('*.png')]):
    relative = path.relative_to(art).as_posix()
    if relative == 'symbols/integrations/overleaf-mark.svg' or relative.startswith(('templates/', 'symbols/guide/')):
        continue
    assets.append({'source': relative, 'bundle': 'Brand/' + path.name})
assert len({x['bundle'] for x in assets}) == len(assets), 'Duplicate runtime asset name'
custom_names = (root / 'design/icons/runtime.txt').read_text().splitlines()
assert len(set(custom_names)) == len(custom_names) and all(re.fullmatch(r'[a-z-]+', name) for name in custom_names), 'Invalid custom icon manifest'
renderer = (root / 'Sources/Remile/App/RemileControls.swift').read_text().split('struct SymbolIcon: View {', 1)[1].split('static func nativeImage', 1)[0]
declarations = dict(re.findall(r'private static let (\w+) = customImage\("([a-z-]+)"', renderer))
system_mappings = re.findall(r'case "([^"]+)": Self\.(\w+)', renderer)
assert len(system_mappings) == len({name for name, _ in system_mappings}), 'Duplicate custom system icon mapping'
mapped = [name for _, name in system_mappings]
mapped += re.findall(r'case \.\w+: Self\.(\w+)', renderer)
assert set(mapped) == set(declarations), 'Custom icon declarations and mappings differ'
renderer_names = set(declarations.values())
extra_symbols = json.loads((root / 'design/extra-symbols.json').read_text())
assert not set(custom_names).intersection(extra_symbols), 'Duplicate extra symbol name'
all_symbol_sources = {name: root / f'design/icons/{name}.svg' for name in custom_names}
all_symbol_sources.update({name: root / path for name, path in extra_symbols.items()})
assert set(all_symbol_sources) == renderer_names, 'Custom icon manifests and renderer differ'
custom_assets = [
    {'source': f'design/icons/{name}.svg', 'bundle': f'RemileIcons/{name}.svg'}
    for name in custom_names
]
assert all((root / item['source']).is_file() for item in custom_assets), 'Missing custom icon'
for item in custom_assets:
    assert ET.parse(root / item['source']).getroot().get('viewBox') == '0 0 24 24', f"Invalid custom icon: {item['source']}"
symbol_catalog = root / 'design/RemileSymbols.xcassets'
symbol_lock = json.loads((root / 'design/RemileSymbols.lock.json').read_text())
assert set(symbol_lock['symbols']) == set(all_symbol_sources), 'EasySymbols lock and manifests differ'
assert {path.name.removesuffix('.symbolset') for path in symbol_catalog.glob('*.symbolset')} == set(all_symbol_sources), 'EasySymbols assets and manifests differ'
for name, source in all_symbol_sources.items():
    asset = symbol_catalog / f'{name}.symbolset/{name}.svg'
    expected = symbol_lock['symbols'][name]
    assert hashlib.sha256(source.read_bytes()).hexdigest() == expected['source'], f'Stale EasySymbols source: {name}'
    assert hashlib.sha256(asset.read_bytes()).hexdigest() == expected['asset'], f'Changed EasySymbols asset: {name}'
uses = {}
for source in sorted((root / 'Sources/Remile').rglob('*.swift')):
    # Literal native system symbols actually referenced by UI code, including Label.
    content = source.read_text()
    names = set()
    for expression in re.findall(r'\b(?:systemName|systemImage|symbol|icon):\s*([^,\n)]+)', content):
        choices = expression.split("?", 1)[-1]
        names.update(re.findall(r'"([a-z][a-z0-9.-]*)"', choices))
    # Include switch results in computed symbol properties and file/sidebar helpers.
    for body in re.findall(r'(?:var symbol: String|func \w+Symbol\([^)]*\) -> String)\s*\{([^}]*)', content):
        names.update(re.findall(r':\s*(?:return\s+)?"([a-z][a-z0-9.-]*)"', body))
    for name in names:
        uses.setdefault(name, []).append(source.relative_to(root).as_posix())
catalogues = {
    art / 'catalogue.json': {'schemaVersion': 1, 'assets': assets, 'customAssets': custom_assets, 'templates': ['templates/help/bubble.json'], 'licences': ['licences/CHATGPT-LICENSE.txt', 'licences/HUGEICONS-LICENSE.txt', 'licences/PHOSPHOR-LICENSE.txt', 'licences/SEARCH-WORDS.txt']},
    art / 'symbols/system-symbols.json': {'schemaVersion': 1, 'format': 'Native SF Symbols names; resolve on the target macOS, do not redistribute Apple artwork.', 'symbols': [{'name': n, 'sources': sorted(p)} for n, p in sorted(uses.items())]},
}
for path, value in catalogues.items():
    text = json.dumps(value, indent=2) + '\n'
    if args.check:
        assert path.read_text() == text, f'Regenerate {path.relative_to(root)} with tools/catalog_artwork.py'
    else:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
print(f'{len(assets) + len(custom_assets)} runtime artwork assets; {len(uses)} native symbol names; catalogues verified' if args.check else f'Catalogued {len(assets) + len(custom_assets)} runtime artwork assets and {len(uses)} native symbol names')
