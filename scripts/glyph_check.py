r"""Check that a page shows the glyphs of its text, in two PDF engines: PDFium
(Chrome, Edge), through pypdfium2, and pdf.js (Firefox), through
scripts/viewer_pdfjs.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/glyph_check.py OUT_DIR              check every document
    checks scripts/glyph_check.py OUT_DIR --self-test  prove the check can fail

OUT_DIR holds what `mix run scripts/glyph_documents.exs OUT_DIR` wrote: one
document per line of scripts/glyph_cases.tsv.

1. The drawn page. Each character is compared with the same character drawn
   from the same font file by FreeType, through Pillow, which shares no code
   with Tincture. It must have the same shape at the same place, and nothing
   may be drawn anywhere else on the page.
2. The copied text. Each engine must give back exactly the characters written.

A file can be right in every structure and still show the wrong glyphs:
through 0.5.0, text in an OpenType font did.

--self-test changes the last code of each document's text, and each document
must then fail in each engine. The renders are left in OUT_DIR.
"""
import json
import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pikepdf
import pypdfium2 as pdfium
from PIL import Image, ImageChops, ImageDraw, ImageFont
from pypdfium2.version import PDFIUM_INFO, PYPDFIUM_INFO

CASES = Path("scripts/glyph_cases.tsv")
FONTS = Path("test/fixtures/fonts")
PDFJS = "scripts/viewer_pdfjs/pdfjs.mjs"
SCALE = 2  # what pdfjs.mjs renders at
PAGE = (640 * SCALE, 120 * SCALE)
SIZE, LEFT, BASELINE = 40 * SCALE, 30 * SCALE, (120 - 45) * SCALE
SELECTORS = range(0xE0100, 0xE01F0)

# Engines smooth and place edges differently. The same glyph overlaps by more
# than this and another one by less: see the figures each run prints.
SAME = 0.70


def cases():
    for line in CASES.read_text(encoding="utf-8").splitlines():
        if not line.startswith("#"):
            name, font, _subset, text = line.split("\t")
            yield name, font, re.sub(r"\\u\{([0-9A-F]+)\}", lambda m: chr(int(m[1], 16)), text)


def node(*args):
    command = ["node", PDFJS, *args]
    result = subprocess.run(command, capture_output=True, text=True, encoding="utf-8")
    if result.returncode != 0:
        raise RuntimeError(f"pdf.js {args[0]} failed: {result.stderr.strip()}")
    return result.stdout.strip()


def ink(image):
    return image.convert("L").point(lambda level: 255 if level < 128 else 0)


def reference(font_file, text):
    """Each character alone on a page: [(character, ink)]."""
    font = ImageFont.truetype(str(FONTS / font_file), SIZE, layout_engine=ImageFont.Layout.BASIC)
    x, drawn = float(LEFT), []
    for character in text:
        page = Image.new("L", PAGE, 255)
        if ord(character) not in SELECTORS:
            ImageDraw.Draw(page).text((x, BASELINE), character, font=font, fill=0, anchor="ls")
            # Pillow measures in whole pixels at this size, so ask at a size
            # that is a whole number of units.
            x += font.font_variant(size=2000).getlength(character) * SIZE / 2000
        drawn.append((character, ink(page)))
    return drawn


def overlap(a, b):
    """Shared ink over all ink, at the best of the placements a pixel apart."""
    best = 0.0
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            moved = ImageChops.offset(b, dx, dy)
            both = ImageChops.darker(a, moved).histogram()[255]
            either = ImageChops.lighter(a, moved).histogram()[255]
            best = max(best, both / either if either else 1.0)
    return best


def compare(render, expected):
    """(lowest overlap of a character, what is wrong)."""
    page = ink(Image.open(render))
    if page.size != PAGE:
        return 0.0, [f"the page is {page.size}, not {PAGE}"]
    wrong, lowest, anywhere = [], 1.0, Image.new("L", PAGE, 0)
    for character, glyph in expected:
        anywhere = ImageChops.lighter(anywhere, glyph)
        box = glyph.getbbox()
        if box is None:
            continue
        area = (box[0] - 2, box[1] - 2, box[2] + 2, box[3] + 2)
        # A neighbour may reach into the area, in both pictures alike.
        whole = Image.new("L", PAGE, 0)
        for _other, other in expected:
            whole = ImageChops.lighter(whole, other)
        same = overlap(page.crop(area), whole.crop(area))
        lowest = min(lowest, same)
        if same < SAME:
            wrong.append(f"U+{ord(character):04X} overlaps {same:.2f}")
    # Ink more than two pixels from any expected ink.
    near = anywhere
    for dx, dy in ((2, 0), (-2, 0), (0, 2), (0, -2), (1, 1), (1, -1), (-1, 1), (-1, -1), (1, 0), (0, 1)):
        near = ImageChops.lighter(near, ImageChops.offset(anywhere, dx, dy))
    stray = ImageChops.subtract(page, near).histogram()[255]
    if stray > 20:
        wrong.append(f"{stray} pixels drawn where nothing should be")
    return lowest, wrong


def render_pdfium(source, png):
    doc = pdfium.PdfDocument(source)
    doc[0].render(scale=SCALE).to_pil().save(png)
    text = doc[0].get_textpage().get_text_range()
    doc.close()
    return text


def change_last_code(source, target):
    """The document with its last character drawn from the code after it."""
    with pikepdf.open(source) as pdf:
        contents = pdf.pages[0].Contents
        data = contents.read_bytes()

        def hex_string(match):
            return b"%s%04X> Tj" % (match[1], int(match[2], 16) + 1)

        def literal(match):
            return b"%s%c) Tj" % (match[1], match[2][0] + 1)

        changed, count = re.subn(rb"(<[0-9A-F]*)([0-9A-F]{4})> Tj", hex_string, data)
        if count == 0:
            changed, count = re.subn(rb"(\([^)]*)([^)])\) Tj", literal, data)
        if count != 1:
            raise RuntimeError(f"{source}: found {count} strings of text, expected 1")
        contents.write(changed)
        pdf.save(target)


def check(out, case, self_test):
    name, font, text = case
    source = out / f"{name}.pdf"
    if self_test:
        broken = out / f"{name}-broken.pdf"
        change_last_code(source, broken)
        source = broken
    expected, results = reference(font, text), []
    pictures = {engine: source.with_name(f"{source.stem}-{engine}.png") for engine in ("PDFium", "pdf.js")}
    node("render", str(source), str(pictures["pdf.js"]))
    with PDFIUM_LOCK:
        copied = {"PDFium": render_pdfium(source, pictures["PDFium"])}
    copied["pdf.js"] = json.loads(node("text", str(source)))[str(source)][0]
    for engine, picture in pictures.items():
        lowest, wrong = compare(picture, expected)
        drawn_wrong = bool(wrong)
        got = "".join(copied[engine].split())
        if got != "".join(text.split()):
            wrong.append(f"copied text is {got!r}")
        results.append((name, engine, lowest, drawn_wrong, wrong))
    return results


def main():
    from threading import Lock

    global PDFIUM_LOCK
    PDFIUM_LOCK = Lock()  # PDFium is not thread-safe
    self_test = "--self-test" in sys.argv
    [out] = [Path(arg) for arg in sys.argv[1:] if arg != "--self-test"]
    print(f"pypdfium2 {PYPDFIUM_INFO}, PDFium {PDFIUM_INFO}, pdf.js {node('version')}")

    with ThreadPoolExecutor(4) as pool:
        groups = list(pool.map(lambda case: check(out, case, self_test), cases()))
    results = [result for group in groups for result in group]

    failed = 0
    for name, engine, lowest, drawn_wrong, wrong in results:
        # In the self-test the drawn page has to give it away, not the text.
        ok = drawn_wrong if self_test else not wrong
        failed += not ok
        note = "; ".join(wrong) or "right"
        print(f"{'PASS' if ok else 'FAIL'}  {name}, {engine}: lowest overlap {lowest:.2f}, {note}")

    what = "broken documents caught" if self_test else "documents right"
    print(f"{len(results) - failed} of {len(results)} {what}")
    sys.exit(1 if failed or not results else 0)


if __name__ == "__main__":
    main()
