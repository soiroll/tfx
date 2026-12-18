"""Check the vendored terminal assets locally, without fetching dependencies."""
import argparse
import base64
import hashlib
from pathlib import Path
import re
import tarfile

EXPECTED = {
    "xtermJavaScriptBase64": "14903579ff54664cd72f8e8699e6961a6272c21863ec1c3b118cdc8af5d4a972",
    "xtermStyleSheetBase64": "854a7c0fb70e8b1a083c16797ab827299fb18744f5ad34f227b48337e33293c6",
    "fitAddonJavaScriptBase64": "ba3ea256ce0620a0992a197d6c9baea64823fc93d8da07a9e366ca9943c18527",
}

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--xterm-package", type=Path)
parser.add_argument("--fit-package", type=Path)
args = parser.parse_args()
if (args.xterm_package is None) != (args.fit_package is None):
    parser.error("Provide both package archives or neither")

source = (Path(__file__).resolve().parents[1] / "tfx/TerminalFileManager/XtermAssets.swift")
assets = dict(re.findall(r'private static let (\w+) = """(.*?)"""', source.read_text(), re.S))
if assets.keys() != EXPECTED.keys():
    raise SystemExit("Unexpected terminal asset list")
decoded_assets = {}
for name, expected in EXPECTED.items():
    decoded = base64.b64decode("".join(assets[name].split()), validate=True)
    decoded_assets[name] = decoded
    if hashlib.sha256(decoded).hexdigest() != expected:
        raise SystemExit(f"Checksum mismatch: {name}")
if args.xterm_package is not None:
    packages = [
        (args.xterm_package, "908e66e04af6c8dc6b00dd3b54de088e2e81e5ed866284fd6c2fb3c2d1c7a3f6", {
            "package/lib/xterm.js": "xtermJavaScriptBase64",
            "package/css/xterm.css": "xtermStyleSheetBase64",
        }),
        (args.fit_package, "26003b4517a132b64e4ff228fd88a5fda3fff5e606c76093f6dcff772e9ecec0", {
            "package/lib/addon-fit.js": "fitAddonJavaScriptBase64",
        }),
    ]
    for archive, expected, members in packages:
        if hashlib.sha256(archive.read_bytes()).hexdigest() != expected:
            raise SystemExit(f"Package checksum mismatch: {archive.name}")
        with tarfile.open(archive, "r:gz") as package:
            for member, name in members.items():
                original = package.extractfile(member)
                if original is None or original.read() != decoded_assets[name]:
                    raise SystemExit(f"Package content mismatch: {member}")
    print("Embedded assets match the pinned npm packages")
print("Vendored terminal asset checksums match")
