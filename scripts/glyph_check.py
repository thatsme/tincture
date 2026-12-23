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
   may be drawn anywhere else on the page. A character with variants must also
   be closer to the one its selector names than to any other.
2. The copied text. Each engine must give back exactly the characters written.
   For text in a form field, the field's saved value must be that text.
3. Text typed into a field. Each engine types it, saves the file, and the
   saved file is compared as above. PDFium puts characters outside WinAnsi in
   a font of its own, whatever the field's font, so it types Latin text only.

A file can be right in every structure and still show the wrong glyphs:
through 0.5.0, text in an OpenType font did.

--self-test changes the last code of each document's text, on the page or in
the field's appearance, and each document must then fail in each engine. The renders are left in OUT_DIR.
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

sys.path.insert(0, "scripts")

from viewer_check import fill_pdfium, fill_pdfjs  # noqa: E402

CASES = Path("scripts/glyph_cases.tsv")
FONTS = Path("test/fixtures/fonts")
PDFJS = "scripts/viewer_pdfjs/pdfjs.mjs"
SCALE = 2  # what pdfjs.mjs renders at
PAGE = (640 * SCALE, 120 * SCALE)
SIZE, LEFT, BASELINE = 40 * SCALE, 30 * SCALE, (120 - 45) * SCALE
SELECTORS = range(0xE0100, 0xE01F0)
# The sequences with a glyph of their own in sequences.otf and sequences.ttf,
# and the private-use character make.py gave that glyph: Pillow draws no
# sequences without a shaping library.
SEQUENCES = {
    "\u845b\U000e0100": "\ue000",
    "\u3402\U000e0101": "\ue001",
    "\u3402\U000e0102": "\ue002",
    "\u8fbb\U000e0100": "\ue003",
}

# Engines smooth and place edges differently. The same glyph overlaps by more
# than this and another one by less: see the figures each run prints.
SAME = 0.70


def cases():
    for line in CASES.read_text(encoding="utf-8").splitlines():
        if not line.startswith("#"):
            name, font, _subset, where, text = line.split("\t")
            yield name, font, where, re.sub(r"\\u\{([0-9A-F]+)\}", lambda m: chr(int(m[1], 16)), text)


def node(*args):
    command = ["node", PDFJS, *args]
    result = subprocess.run(command, capture_output=True, text=True, encoding="utf-8")
    if result.returncode != 0:
        raise RuntimeError(f"pdf.js {args[0]} failed: {result.stderr.strip()}")
    return result.stdout.strip()


def ink(image):
    return image.convert("L").point(lambda level: 255 if level < 128 else 0)


def reference(font_file, text):
    """Each character alone on a page, a selector with the one before it:
    [(character, ink, [ink of each other variant])]."""
    font = ImageFont.truetype(str(FONTS / font_file), SIZE, layout_engine=ImageFont.Layout.BASIC)
    named = SEQUENCES if font_file.startswith("sequences.") else {}

    def draw(glyph, x):
        page = Image.new("L", PAGE, 255)
        ImageDraw.Draw(page).text((x, BASELINE), glyph, font=font, fill=0, anchor="ls")
        return ink(page)

    x, drawn = float(LEFT), []
    for unit in re.findall("[^\U000e0100-\U000e01ef][\U000e0100-\U000e01ef]?", text):
        base = unit[0]
        glyph = named.get(unit, base)
        variants = {base, *(named[each] for each in named if each[0] == base)}
        drawn.append((unit, draw(glyph, x), [draw(v, x) for v in variants - {glyph}]))
        # Pillow measures in whole pixels at this size, so ask at a size
        # that is a whole number of units.
        x += font.font_variant(size=2000).getlength(glyph) * SIZE / 2000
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


def numbers(unit):
    return " ".join(f"U+{ord(character):04X}" for character in unit)


def corner(image):
    return (image.getbbox() or (0, 0))[:2]


def compare(render, expected, where):
    """(lowest overlap of a character, what is wrong)."""
    page = ink(Image.open(render))
    if page.size != PAGE:
        return 0.0, [f"the page is {page.size}, not {PAGE}"]
    if where in ("field", "typed"):
        # Each engine places a field's text by its own rule, so it is compared
        # from where its ink starts.
        together = Image.new("L", PAGE, 0)
        for _unit, glyph, _others in expected:
            together = ImageChops.lighter(together, glyph)
        (x, y), (from_x, from_y) = corner(page), corner(together)

        def moved(glyph):
            return ImageChops.offset(glyph, x - from_x, y - from_y)

        expected = [
            (unit, moved(glyph), [moved(other) for other in others])
            for unit, glyph, others in expected
        ]
    wrong, lowest, anywhere = [], 1.0, Image.new("L", PAGE, 0)
    for unit, glyph, others in expected:
        anywhere = ImageChops.lighter(anywhere, glyph)
        box = glyph.getbbox()
        if box is None:
            continue
        area = (box[0] - 2, box[1] - 2, box[2] + 2, box[3] + 2)
        # A neighbour may reach into the area, in both pictures alike.
        whole = Image.new("L", PAGE, 0)
        for _unit, other, _others in expected:
            whole = ImageChops.lighter(whole, other)
        same = overlap(page.crop(area), whole.crop(area))
        lowest = min(lowest, same)
        if same < SAME:
            wrong.append(f"{numbers(unit)} overlaps {same:.2f}")
        closest = max((overlap(page.crop(area), other.crop(area)) for other in others), default=0)
        if same >= SAME and closest >= same:
            wrong.append(f"{numbers(unit)} is drawn as another variant, {closest:.2f} to {same:.2f}")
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
    doc.init_forms()
    doc[0].render(scale=SCALE, may_draw_forms=True).to_pil().save(png)
    text = doc[0].get_textpage().get_text_range()
    doc.close()
    return text


def change_last_code(source, target, where):
    """The document with its last character drawn from the code after it."""
    with pikepdf.open(source) as pdf:
        page = pdf.pages[0]
        drawing = page.Contents if where in ("page", "beside") else page.Annots[0].AP.N
        fonts = (page if where in ("page", "beside") else drawing).Resources.Font
        operations = [list(each) for each in pikepdf.parse_content_stream(drawing)]
        shown = [each for each in operations if str(each[1]) == "Tj"]
        if len(shown) != 1:
            raise RuntimeError(f"{source}: found {len(shown)} strings of text, expected 1")
        # One byte per code in a simple font, two in a Type0 font: a last byte
        # of FF would carry, and no case has one.
        assert all(font.Subtype in ("/Type0", "/TrueType", "/Type1") for font in fonts.values())
        codes = bytearray(bytes(shown[0][0][0]))
        codes[-1] += 1
        shown[0][0] = [pikepdf.String(bytes(codes))]
        drawing.write(pikepdf.unparse_content_stream([(o, op) for o, op in operations]))
        pdf.save(target)


def field_value(source):
    with pikepdf.open(source) as pdf:
        return str(pdf.Root.AcroForm.Fields[0].V)


def check_engine(out, case, engine, self_test):
    name, font, where, text = case
    source = out / f"{name}.pdf"
    if where == "typed":
        source = out / f"{name}-{engine}-saved.pdf"
        fill = {"PDFium": fill_pdfium, "pdf.js": fill_pdfjs}[engine]
        fill(str(out / f"{name}.pdf"), str(source), {"text": text})
    if self_test:
        broken = out / f"{name}-{engine}-broken.pdf"
        change_last_code(source, broken, where)
        source = broken
    picture = source.with_name(f"{source.stem}-{engine}.png")
    if engine == "PDFium":
        copied = render_pdfium(source, picture)
    else:
        node("render", str(source), str(picture))
        copied = json.loads(node("text", str(source)))[str(source)][0]
    if where in ("field", "typed"):
        copied = field_value(source)
    lowest, wrong = compare(picture, reference(font, text), where)
    drawn_wrong = bool(wrong)
    if "".join(copied.split()) != "".join(text.split()):
        wrong.append(f"the text is {copied!r}")
    return name, engine, lowest, drawn_wrong, wrong


def check(out, case, self_test):
    _name, _font, where, text = case
    results = [check_engine(out, case, "pdf.js", self_test)]
    if where != "typed" or all(ord(character) < 256 for character in text):
        with PDFIUM_LOCK:
            results.insert(0, check_engine(out, case, "PDFium", self_test))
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

    what = "broken texts caught" if self_test else "texts right"
    print(f"{len(results) - failed} of {len(results)} {what}")
    sys.exit(1 if failed or not results else 0)


if __name__ == "__main__":
    main()
