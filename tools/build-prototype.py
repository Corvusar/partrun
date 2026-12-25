#!/usr/bin/env python3
"""Bundle editable prototype sources into the standalone HTML preview."""

import argparse
import html
import json
import re
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "docs" / "prototype"
PREVIEW = ROOT / "docs" / "partrun-prototype.html"
PAGE_KEY = re.compile(r"\{\{([a-z][a-zA-Z0-9.]+)\}\}")
JS_KEY = re.compile(r'\b(?:t|copy)\("([a-z][a-zA-Z0-9.]+)"')


def render():
    page = (SOURCES / "page.html").read_text(encoding="utf-8")
    strings = json.loads((SOURCES / "en.json").read_text(encoding="utf-8"))
    if not all(isinstance(value, str) and value for value in strings.values()):
        raise ValueError("Each English key needs a nonempty string.")
    script = (SOURCES / "app.js").read_text(encoding="utf-8").rstrip()
    keys = set(PAGE_KEY.findall(page)) | set(JS_KEY.findall(script))
    missing = keys - strings.keys()
    if missing:
        raise ValueError(f"Missing English keys: {', '.join(sorted(missing))}")

    page = PAGE_KEY.sub(lambda match: html.escape(strings[match[1]]), page)
    css = "\n".join((SOURCES / name).read_text(encoding="utf-8").rstrip() for name in ("tokens.css", "prototype.css"))
    catalog = json.dumps(strings, ensure_ascii=False, separators=(",", ":")).replace("<", "\\u003c")
    return (page.replace("<!-- style -->", f"<style>\n{css}\n</style>")
            .replace("<!-- catalog -->", f'<script id="english-strings" type="application/json">{catalog}</script>')
            .replace("<!-- script -->", f"<script>\n{script}\n</script>"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="verify the standalone preview is current")
    args = parser.parse_args()
    generated = render()
    if args.check:
        if not PREVIEW.is_file() or PREVIEW.read_text(encoding="utf-8") != generated:
            parser.exit(1, "Preview is out of date. Run python3 tools/build-prototype.py.\n")
        print("Standalone prototype is current.")
    else:
        PREVIEW.write_text(generated, encoding="utf-8")
        print(f"Built {PREVIEW.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
