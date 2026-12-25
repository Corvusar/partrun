#!/usr/bin/env python3
"""Catch app copy that would show a raw key: keys missing from the string catalog, and
ternaries of two catalog keys, which SwiftUI reads as a plain String instead of a key."""
import json
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent / "ios/PartRun"
catalog = json.loads((root / "Localizable.xcstrings").read_text())["strings"]
# "run.useStock %lld" is used as "run.useStock \(count)".
stems = {key.split(" ")[0] for key in catalog}
KEY = re.compile(r'"([a-z][A-Za-z0-9]*(?:\.[A-Za-z0-9]+)+)( \\\(|")')
# Literals in these positions are symbols, identifiers or URLs, not copy.
NOT_COPY = re.compile(r'(systemImage|systemName|Image|identifier|Identifier|forKey|bundleIdentifier|'
                      r'withIdentifier|subsystem|category|appending|domain|Notification\.Name|suiteName)\s*[:(]\s*'
                      r'(?:[^"]*\?\s*)?(?:"[^"]*"\s*:\s*)?$')
TERNARY = re.compile(r'\?\s*"([a-z][\w]*(?:\.\w+)+)"\s*:\s*"([a-z][\w]*(?:\.\w+)+)"')

# SF Symbol names look like keys. Catalog keys never start with these.
SYMBOLS = {"arrow", "bubble", "camera", "checkmark", "checklist", "chevron", "circle", "clock", "doc", "ellipsis",
           "exclamationmark", "folder", "gearshape", "hand", "iphone", "line", "list", "location", "lock",
           "magnifyingglass", "map", "minus", "paperplane", "pencil", "person", "photo", "plus", "qrcode",
           "questionmark", "shippingbox", "square", "trash", "wifi", "xmark"}
overlap = SYMBOLS & {stem.split(".")[0] for stem in stems}
assert not overlap, f"catalog keys start with symbol names: {overlap}"

problems = []
for path in sorted(root.glob("*.swift")):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        code = line.split("//")[0] if '"' not in line.split("//")[0][-1:] else line
        for match in KEY.finditer(code):
            stem = match[1]
            if stem in stems or stem.split(".")[0] in SYMBOLS or NOT_COPY.search(code[:match.start()]):
                continue
            # Strings that only look like keys: file names, hosts, reverse-DNS IDs.
            if stem.startswith(("com.", "partrun.", "v1.")) or stem.endswith((".swift", ".json", ".png", ".jpg", ".com", ".site", ".sqlite3")):
                continue
            problems.append(f"{path.name}:{number}: '{stem}' isn't in Localizable.xcstrings")
        for match in TERNARY.finditer(code):
            if match[1] in stems and match[2] in stems and "LocalizedStringKey(" not in code[:match.start()][-60:]:
                problems.append(f"{path.name}:{number}: a ternary of two keys becomes a String and shows "
                                f"'{match[1]}'. Wrap the first in LocalizedStringKey(...)")
if problems:
    print("\n".join(problems), file=sys.stderr)
    sys.exit(1)
print(f"Strings: {len(stems)} keys, no missing keys or plain-String ternaries")
