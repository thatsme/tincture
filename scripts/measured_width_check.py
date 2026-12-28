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
with kerning has to be caught in them, in each engine.

Through 0.5.12 a paragraph with fallback fonts or ligatures was measured in the
font that was asked for, and by the letters of a ligature. The files whose names
begin with column- hold such paragraphs, right-aligned, justified, turned by 90
degrees, hyphenated and right-to-left. Every line has to end at the margin, and in
those that end in -broken every line that does not has to be caught.

The exit status is 1 if a line is wrong, or if a broken one is not caught.
"""
import ctypes
import json
import subprocess
import sys
from pathlib import Path

import pypdfium2 as pdfium
import pypdfium2.raw as raw

LEFT, MARGIN, TOP, LEADING = 20, 300, 380, 20
COLUMN_LEFT, COLUMN_RIGHT, COLUMN_TOP = 100, 300, 360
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


def pdfjs_places(path):
    command = ["node", "scripts/viewer_pdfjs/pdfjs.mjs", "places", str(path)]
    result = subprocess.run(command, capture_output=True, text=True, encoding="utf-8")
    if result.returncode != 0:
        raise RuntimeError(f"pdf.js failed: {result.stderr.strip()}")
    return json.loads(result.stdout)


def pdfjs_ends(path):
    lines = {}
    for text, x, y, width in pdfjs_places(path):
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


def along(x, y, turned):
    """(where a point is along its line, which line it is on) in a column"""
    if turned:  # by 90 degrees, about the corner where the first line begins
        x, y = COLUMN_LEFT + y - COLUMN_TOP, COLUMN_TOP - (x - COLUMN_LEFT)
    return x, round((COLUMN_TOP - y) / LEADING)


def pdfium_column(path, turned):
    """How far each line of the column ends from its margin."""
    text = pdfium.PdfDocument(path)[0].get_textpage()
    x, y, box = ctypes.c_double(), ctypes.c_double(), raw.FS_RECTF()
    lines = {}
    for i in range(text.count_chars()):
        character = chr(raw.FPDFText_GetUnicode(text.raw, i))
        if raw.FPDFText_IsGenerated(text.raw, i) == 1 or not character.strip():
            continue
        raw.FPDFText_GetCharOrigin(text.raw, i, ctypes.byref(x), ctypes.byref(y))
        # The loose box of a character is as wide as its advance.
        assert raw.FPDFText_GetLooseCharBox(text.raw, i, ctypes.byref(box))
        line = along(x.value, y.value, turned)[1]
        end = along(box.right, box.top, turned)[0]
        lines[line] = max(lines.get(line, 0), end)
    return [lines[line] - COLUMN_RIGHT for line in sorted(lines)]


def pdfjs_column(path, turned):
    lines = {}
    for text, x, y, width in pdfjs_places(path):
        if text.strip():
            start, line = along(x, y, turned)
            lines[line] = max(lines.get(line, 0), start + width)
    return [lines[line] - COLUMN_RIGHT for line in sorted(lines)]


def off_the_margin(ends, justified):
    """The lines that do not end where they have to. The last one of a justified
    column may end before the margin, and not after it."""
    last = len(ends) - 1
    return [
        line
        for line, off in enumerate(ends)
        if (off if justified and line == last else abs(off)) > ALLOWED
    ]


def check_columns(out):
    """The columns with fallback fonts and ligatures; returns how many failed."""
    failed = files = 0
    for row in (out / "columns.tsv").read_text(encoding="utf-8").splitlines():
        name, turned, justified, ends = row.split("\t")
        turned, justified = turned == "true", justified == "true"
        expected = list(map(float, ends.split()))
        broken = name.endswith("-broken")
        files += 1
        for engine, read in (("PDFium", pdfium_column), ("pdf.js", pdfjs_column)):
            found = read(out / f"{name}.pdf", turned)
            assert len(found) == len(expected), f"{name}, {engine}: {len(found)} lines"
            # The engine has to put every line where the operations do, broken or not.
            differ = max(abs(a - b) for a, b in zip(found, expected))
            wrong = off_the_margin(found, justified)
            wanted = off_the_margin(expected, justified) if broken else []
            ok = wrong == wanted and differ <= ALLOWED and (not broken or len(wanted) >= 3)
            failed += not ok
            result = (
                f"{len(wrong)} of {len(wanted)} caught, at most {max(map(abs, found)):.1f} points off"
                if broken
                else f"{len(found) - len(wrong)} of {len(found)} lines right"
            )
            print(f"{'PASS' if ok else 'FAIL'}  {name}, {engine}: {result}", *([] if ok else [found]))
    assert files >= 45, f"only {files} columns"
    return failed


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
    failed += check_columns(out)
    print("every text is as wide as it was measured" if not failed else f"{failed} failed")
    sys.exit(1 if failed or not files else 0)


if __name__ == "__main__":
    main()
