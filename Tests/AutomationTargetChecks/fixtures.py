"""Generate isolated source archives for the automation checks."""

import sys
from pathlib import Path
from zipfile import ZipFile

root = Path(sys.argv[1])
root.mkdir(parents=True, exist_ok=True)
files = {
    "main.tex": b"\\documentclass{article}\n\\begin{document}\nFree project baseline.\n\\end{document}\n",
    "refs.bib": b"@article{test,title={Example}}\n",
    "contents/part.tex": b"Nested source.\n",
    "images/marker.bin": bytes([0, 1, 2, 255]),
}
with ZipFile(root / "source.zip", "w") as target:
    for name, data in files.items():
        target.writestr(name, data)
for name, entry in [
    ("traversal", "../escape.tex"),
    ("git", ".git/config"),
    ("backslash", "folder\\escape.tex"),
    ("absolute", "/escape.tex"),
]:
    with ZipFile(root / (name + ".zip"), "w") as target:
        target.writestr(entry, "Unsafe synthetic entry")
with ZipFile(root / "nested.zip", "w") as target:
    for name, data in files.items():
        target.writestr("Wrapped/" + name, data)
    target.writestr("__MACOSX/._Wrapped", b"Finder metadata")
with ZipFile(root / "broken.zip", "w") as target:
    for name, data in files.items():
        target.writestr(name, data.replace(b"\\documentclass", b"documentclass") if name == "main.tex" else data)
