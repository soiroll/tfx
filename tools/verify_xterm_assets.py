"""Check the vendored terminal assets locally, without fetching dependencies."""
import base64
import hashlib
from pathlib import Path
import re

EXPECTED = {
    "xtermJavaScriptBase64": "14903579ff54664cd72f8e8699e6961a6272c21863ec1c3b118cdc8af5d4a972",
    "xtermStyleSheetBase64": "854a7c0fb70e8b1a083c16797ab827299fb18744f5ad34f227b48337e33293c6",
    "fitAddonJavaScriptBase64": "ba3ea256ce0620a0992a197d6c9baea64823fc93d8da07a9e366ca9943c18527",
}

source = (Path(__file__).resolve().parents[1] / "tfx/TerminalFileManager/XtermAssets.swift")
assets = dict(re.findall(r'private static let (\w+) = """(.*?)"""', source.read_text(), re.S))
if assets.keys() != EXPECTED.keys():
    raise SystemExit("Unexpected terminal asset list")
for name, expected in EXPECTED.items():
    decoded = base64.b64decode("".join(assets[name].split()), validate=True)
    if hashlib.sha256(decoded).hexdigest() != expected:
        raise SystemExit(f"Checksum mismatch: {name}")
print("Vendored terminal asset checksums match")
