"""Check that a text is as wide on the page as Tincture measured it, in two PDF
engines: PDFium (Chrome, Edge), through pypdfium2, and pdf.js (Firefox), through
scripts/viewer_pdfjs.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/measured_width_check.py OUT_DIR

OUT_DIR holds what `mix run scripts/measured_width_documents.exs OUT_DIR` wrote.

On each line of a page a text stands twice. At the left a bar follows it, and the
bar has to stand where the measured width ends. At the right it has to end at the
margin. The engines say where: PDFium gives the origin of every character, and
pdf.js the start and the width of every piece of text.

Through 0.5.11 the measured width had kerning in it that was not drawn. The files
that end in -broken are laid out that way, and every line whose text has a pair
with kerning has to be caught in them, in each engine. The exit status is 1 if a
line is wrong, or if a broken one is not caught.
"""
import ctypes
import json
import subprocess
import sys
from pathlib import Path

import pypdfium2 as pdfium
import pypdfium2.raw as raw

LEFT, MARGIN, TOP, LEADING = 20, 300, 380, 20
ALLOWED = 0.05  # points; the smallest kerning in the texts is ten times that


def pdfium_ends(path):
    """{line: (where the text at the left ends, where the one at the right ends)}"""
    text = pdfium.PdfDocument(path)[0].get_textpage()
    x, y = ctypes.c_double(), ctypes.c_double()
    lines = {}
    for i in range(text.count_chars()):
        if raw.FPDFText_IsGenerated(text.raw, i) == 1:
            continue
        raw.FPDFText_GetCharOrigin(text.raw, i, ctypes.byref(x), ctypes.byref(y))
        character = chr(raw.FPDFText_GetUnicode(text.raw, i))
        lines.setdefault(round((TOP - y.value) / LEADING), []).append((x.value, character))
    ends = {}
    for line, characters in lines.items():
        bar = next(x for x, character in characters if character == "|")
        if len(characters) > 1:
            last, before = max(characters), max(each for each in characters if each[0] < bar)
            # The character before the bar is the same one, and shows its width.
            assert before[1] == last[1], f"{path}, line {line}: {characters}"
            ends[line] = bar, last[0] + bar - before[0]
    return ends


def pdfjs_ends(path):
    command = ["node", "scripts/viewer_pdfjs/pdfjs.mjs", "places", str(path)]
    result = subprocess.run(command, capture_output=True, text=True, encoding="utf-8")
    if result.returncode != 0:
        raise RuntimeError(f"pdf.js failed: {result.stderr.strip()}")
    lines = {}
    for text, x, y, width in json.loads(result.stdout):
        if text.strip():
            lines.setdefault(round((TOP - y) / LEADING), []).append((x, x + width))
    # The last line is a bar alone, and shows its width.
    [(start, end)] = lines.pop(max(lines))
    middle = (LEFT + MARGIN) / 2
    return {
        line: (
            max(right for left, right in pieces if left < middle) - (end - start),
            max(right for left, right in pieces if left > middle),
        )
        for line, pieces in lines.items()
    }


def main():
    [out] = map(Path, sys.argv[1:])
    files = {}
    for row in (out / "widths.tsv").read_text(encoding="utf-8").splitlines():
        name, text, width, kerning = row.split("\t")
        files.setdefault(name, []).append((text, float(width), float(kerning)))
    failed = 0
    for name, rows in files.items():
        broken = name.endswith("-broken")
        for engine, read in (("PDFium", pdfium_ends), ("pdf.js", pdfjs_ends)):
            ends = read(out / f"{name}.pdf")
            assert sorted(ends) == list(range(len(rows))), f"{name}, {engine}: lines {sorted(ends)}"
            wrong, worst = [], 0.0
            for line, (text, width, _kerning) in enumerate(rows):
                left, right = ends[line]
                off = left - LEFT - width, right - MARGIN
                worst = max(worst, *map(abs, off))
                # Both ends have to be right, and in a broken file both wrong.
                if (min if broken else max)(map(abs, off)) > ALLOWED:
                    wrong.append(text)
            wanted = [text for text, _width, kerning in rows if kerning] if broken else []
            ok = wrong == wanted and (not broken or len(wanted) >= 3)
            failed += not ok
            found = f"{len(wrong)} of {len(wanted)} caught" if broken else f"{len(rows) - len(wrong)} of {len(rows)} right"
            print(f"{'PASS' if ok else 'FAIL'}  {name}, {engine}: {found}, at most {worst:.3f} points off", *([] if ok else [wrong]))
    print("every text is as wide as it was measured" if not failed else f"{failed} failed")
    sys.exit(1 if failed or not files else 0)


if __name__ == "__main__":
    main()
