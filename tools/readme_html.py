#!/usr/bin/env python3
"""Generate README.html from README.md (single-file, styled, SELF-CONTAINED:
every local image is embedded as a base64 data URI, so the file travels and
renders standalone — release archives ship it without sibling folders).

Usage: python3 tools/readme_html.py [input.md] [output.html]
Defaults: README.md -> README.html
"""
import base64
import mimetypes
import pathlib
import re
import sys

import markdown

CSS = """
:root { color-scheme: light dark; }
body { font: 15px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
       max-width: 880px; margin: 0 auto; padding: 32px 20px 64px;
       color: #1d1d1f; background: #fff; }
@media (prefers-color-scheme: dark) { body { color: #e8e8ed; background: #161617; }
  a { color: #6cb2ff; } th, td { border-color: #3a3a3c !important; }
  tr:nth-child(2n) td { background: #1f1f21; } code { background: #2a2a2c; }
  pre code { background: none; } blockquote { color: #a1a1a6; } hr { border-color: #3a3a3c; } }
h1, h2, h3 { line-height: 1.25; }
h1 { font-size: 1.9em; margin-top: 0.2em; }
h2 { border-bottom: 1px solid #d2d2d7; padding-bottom: 0.25em; margin-top: 1.8em; }
a { color: #0066cc; text-decoration: none; }
a:hover { text-decoration: underline; }
img { max-width: 100%; border-radius: 8px; box-shadow: 0 1px 4px rgba(0,0,0,.25); margin: 8px 0; }
code { font: 13px/1.5 ui-monospace, SFMono-Regular, Menlo, monospace; background: #f0f0f2; padding: 1px 5px; border-radius: 4px; }
pre { background: #f6f6f8; padding: 12px 14px; border-radius: 8px; overflow-x: auto; }
pre code { background: none; padding: 0; }
table { border-collapse: collapse; margin: 12px 0; width: 100%; font-size: 14px; }
th, td { border: 1px solid #d2d2d7; padding: 6px 10px; text-align: left; vertical-align: top; }
tr:nth-child(2n) td { background: #fafafa; }
blockquote { margin: 0; padding-left: 14px; border-left: 3px solid #d2d2d7; color: #555; }
hr { border: none; border-top: 1px solid #d2d2d7; margin: 2em 0; }
li { margin: 2px 0; }
"""


def embed_images(body: str, base: pathlib.Path) -> str:
    """v0.14: rewrite local <img src="…"> to base64 data URIs so the HTML is
    one self-contained file. Remote (http…) and data: srcs pass through."""
    def repl(m: re.Match) -> str:
        tag, src = m.group(0), m.group(1)
        if src.startswith(("http://", "https://", "data:")):
            return tag
        path = (base / src).resolve()
        if not path.is_file():
            print(f"warning: image not found: {src}", file=sys.stderr)
            return tag
        mime = mimetypes.guess_type(path.name)[0] or "application/octet-stream"
        b64 = base64.b64encode(path.read_bytes()).decode("ascii")
        return tag.replace(f'src="{src}"', f'src="data:{mime};base64,{b64}"')

    return re.sub(r'<img[^>]*\bsrc="([^"]+)"[^>]*>', repl, body)


def main() -> int:
    src = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "README.md")
    dst = pathlib.Path(sys.argv[2] if len(sys.argv) > 2 else "README.html")
    text = src.read_text(encoding="utf-8")
    body = markdown.markdown(
        text,
        extensions=["tables", "fenced_code", "sane_lists", "attr_list"],
    )
    body = embed_images(body, src.resolve().parent)
    html = (
        "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n"
        "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
        f"<title>{src.stem} — Mac Native Monitor</title>\n"
        f"<style>{CSS}</style>\n</head>\n<body>\n{body}\n</body>\n</html>\n"
    )
    dst.write_text(html, encoding="utf-8")
    print(f"wrote {dst} ({len(html)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
