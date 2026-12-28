r"""Check that a page shows the characters of its text in the standard 14 fonts,
each at its place, in two PDF engines: PDFium (Chrome, Edge), through pypdfium2,
and pdf.js (Firefox), through scripts/viewer_pdfjs.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/standard_font_check.py OUT_DIR              check every document
    checks scripts/standard_font_check.py OUT_DIR --self-test  prove the check can fail

OUT_DIR holds what `mix run scripts/standard_font_documents.exs OUT_DIR` wrote.

These fonts are not embedded, so each engine draws them with fonts of its own,
and there is no font file to compare with. The reference is a second document,
which this script writes with pikepdf and in which Tincture has no part. It asks
for every glyph by the name Adobe gives it, and places each word by the widths
Adobe gives the characters before it (test/fixtures/standard_fonts). The
engine's own widths would not do: in PDFium's fonts a few characters, such as
the Euro sign of Helvetica, are wider than in Adobe's.
Both documents are drawn by the same engine. Each word must have the same shape
at the same place, nothing may be drawn anywhere else, and the engine must give
back the text that was written.

Through 0.5.10 a text with "\u00e4" or "\u20ac" showed other characters, and
"\u20ac" was measured as having no width.

--self-test checks two broken copies of each document, and the drawn page must
give away each of them in each engine: one without the font's /Encoding (in
Symbol and ZapfDingbats, which have none, with the first character changed), and
one in which "\u20ac" (there the first character) was measured as zero, so that
the rest of its line stands too far to the left.
"""
import json
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Lock

import pikepdf
import pypdfium2 as pdfium
from PIL import Image, ImageChops
from pypdfium2.version import PDFIUM_INFO, PYPDFIUM_INFO

ADOBE = Path("test/fixtures/standard_fonts/adobe.tsv")
PDFJS = "scripts/viewer_pdfjs/pdfjs.mjs"
SCALE = 2  # what pdfjs.mjs renders at
SIZE, LEFT, TOP, LEADING, PAGE = 20, 20, 400, 30, (620, 440)
OWN_ENCODING = ("Symbol", "ZapfDingbats")
# The column of a font's widths in ADOBE.
WIDTHS = {
    "Courier": 0, "Courier-Bold": 0, "Courier-Oblique": 0, "Courier-BoldOblique": 0,
    "Helvetica": 1, "Helvetica-Oblique": 1, "Helvetica-Bold": 2, "Helvetica-BoldOblique": 2,
    "Times-Roman": 3, "Times-Bold": 4, "Times-Italic": 5, "Times-BoldItalic": 6,
    "Symbol": 0, "ZapfDingbats": 0,
}
# The same glyph at the same place overlaps by more than this: see the figures
# each run prints.
SAME = 0.80
SOFT_HYPHEN = "\u00ad"
PDFIUM_LOCK = Lock()  # PDFium is not thread-safe


def adobe(font):
    """{character: (glyph name, width)}"""
    wanted = font if font in OWN_ENCODING else "Latin"
    rows = [line.split("\t") for line in ADOBE.read_text(encoding="utf-8").splitlines() if line[0] != "#"]
    return {
        chr(int(code, 16)): (name, int(widths[WIDTHS[font]]))
        for kind, code, name, *widths in rows
        if kind == wanted
    }


def documents(out):
    """{font: [[word]]}"""
    fonts = {}
    for row in (out / "words.tsv").read_text(encoding="utf-8").split("\n")[:-1]:
        font, line, word = row.split("\t")
        lines = fonts.setdefault(font, [])
        if int(line) == len(lines):
            lines.append([])
        lines[-1].append(word)
    return fonts


def write_reference(font, lines, target):
    """The words in red and blue by turns, which tells them apart. A soft hyphen
    is not drawn."""
    glyphs = adobe(font)
    codes = {character: i for i, character in enumerate(glyphs, 1)}
    pdf = pikepdf.new()
    pdf.add_blank_page(page_size=PAGE)
    page = pdf.pages[0]
    page.Resources = pikepdf.Dictionary(
        Font=pikepdf.Dictionary(
            R=pikepdf.Dictionary(
                Type=pikepdf.Name.Font,
                Subtype=pikepdf.Name.Type1,
                BaseFont=pikepdf.Name("/" + font),
                Encoding=pikepdf.Dictionary(
                    Type=pikepdf.Name.Encoding,
                    Differences=pikepdf.Array([1, *(pikepdf.Name("/" + name) for name, _ in glyphs.values())]),
                ),
            )
        )
    )

    def shown(text):
        return pikepdf.String(bytes(codes[character] for character in text if character != SOFT_HYPHEN))

    operations = []
    for i, words in enumerate(lines):
        x = LEFT
        for j, word in enumerate(words):
            operations += [([], "BT"), ([pikepdf.Name.R, SIZE], "Tf"), ([1 - j % 2, 0, j % 2], "rg")]
            operations += [([round(x, 4), TOP - LEADING * i], "Td"), ([shown(word)], "Tj"), ([], "ET")]
            advance = sum(glyphs[character][1] for character in word + " " if character != SOFT_HYPHEN)
            x += advance * SIZE / 1000
    page.Contents = pdf.make_stream(
        pikepdf.unparse_content_stream([(o, pikepdf.Operator(op)) for o, op in operations])
    )
    pdf.save(target)


def operations_of(pdf):
    return [[list(o), str(op)] for o, op in pikepdf.parse_content_stream(pdf.pages[0])]


def save(pdf, operations, target):
    content = pikepdf.unparse_content_stream([(o, pikepdf.Operator(op)) for o, op in operations])
    pdf.pages[0].Contents = pdf.make_stream(content)
    pdf.save(target)


def without_encoding(font, source, target):
    with pikepdf.open(source) as pdf:
        operations = operations_of(pdf)
        if font in OWN_ENCODING:
            first = next(each for each in operations if each[1] == "Tj")
            first[0] = [pikepdf.String(bytes([bytes(first[0][0])[0] + 1]))]
        else:
            [entry] = pdf.pages[0].Resources.Font.values()
            del entry.Encoding
        save(pdf, operations, target)


def with_zero_width(font, source, target):
    """What follows the character on its line, moved left by its width."""
    character = "!" if font in OWN_ENCODING else "\u20ac"
    code = character.encode("cp1252")
    width = adobe(font)[character][1] * SIZE / 1000
    with pikepdf.open(source) as pdf:
        operations, line, place, moved = operations_of(pdf), None, None, 0
        for each in operations:
            if each[1] == "Td":
                place = each
                if float(each[0][1]) == line:
                    each[0][0] = float(each[0][0]) - width
                    moved += 1
            elif each[1] == "Tj" and bytes(each[0][0]) == code and line is None:
                line = float(place[0][1])
        assert moved, f"{source}: nothing follows {character}"
        save(pdf, operations, target)


BROKEN = {"no-encoding": without_encoding, "zero-width": with_zero_width}


def node(*args):
    command = ["node", PDFJS, *args]
    result = subprocess.run(command, capture_output=True, text=True, encoding="utf-8")
    if result.returncode != 0:
        raise RuntimeError(f"pdf.js {args[0]} failed: {result.stderr.strip()}")
    return result.stdout.strip()


def draw(engine, source):
    """(the page, its text)"""
    if engine == "PDFium":
        with PDFIUM_LOCK:
            doc = pdfium.PdfDocument(source)
            image = doc[0].render(scale=SCALE).to_pil().convert("RGB")
            text = doc[0].get_textpage().get_text_range()
            doc.close()
        return image, text
    picture = source.with_name(f"{source.stem}-pdfjs.png")
    node("render", str(source), str(picture))
    return Image.open(picture).convert("RGB"), json.loads(node("text", str(source)))[str(source)][0]


def ink(image):
    red, green, blue = image.split()
    darkest = ImageChops.darker(ImageChops.darker(red, green), blue)
    return darkest.point(lambda level: 255 if level < 128 else 0)


def places(reference, lines):
    """[(word, the box around its ink)]"""
    red, _green, blue = reference.split()
    colours = (ImageChops.subtract(red, blue), ImageChops.subtract(blue, red))
    masks = [each.point(lambda level: 255 if level > 127 else 0) for each in colours]
    found = []
    for i, words in enumerate(lines):
        middle = (PAGE[1] - TOP + LEADING * i) * SCALE
        band = (0, middle - 44, reference.width, middle + 16)
        runs = []
        crops = [mask.crop(band) for mask in masks]
        for x in range(reference.width):
            colour = next((c for c in (0, 1) if crops[c].crop((x, 0, x + 1, 60)).getbbox()), None)
            if colour is not None:
                if not runs or runs[-1][0] != colour:
                    runs.append([colour, x, x])
                runs[-1][2] = x
        if len(runs) != len(words):
            raise RuntimeError(f"the reference shows {len(runs)} words of {len(words)} in line {i}")
        for word, (colour, first, last) in zip(words, runs):
            _, top, _, bottom = crops[colour].crop((first, 0, last + 1, 60)).getbbox()
            found.append((word, (first - 2, band[1] + top - 2, last + 3, band[1] + bottom + 2)))
    return found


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


def compare(page, reference, lines):
    """(lowest overlap, the words drawn wrong, pixels of stray ink)"""
    drawn, wanted = ink(page), ink(reference)
    wrong, lowest = [], 1.0
    for word, box in places(reference, lines):
        same = overlap(drawn.crop(box), wanted.crop(box))
        lowest = min(lowest, same)
        if same < SAME:
            wrong.append(word)
    near = wanted
    for dx, dy in ((2, 0), (-2, 0), (0, 2), (0, -2), (1, 1), (1, -1), (-1, 1), (-1, -1), (1, 0), (0, 1)):
        near = ImageChops.lighter(near, ImageChops.offset(wanted, dx, dy))
    return lowest, wrong, ImageChops.subtract(drawn, near).histogram()[255]


def check(out, font, lines, engine, broken):
    source, reference = out / f"{font}.pdf", out / f"{font}-reference.pdf"
    if broken:
        source = out / f"{font}-{broken}.pdf"
    page, text = draw(engine, source)
    wanted, _text = draw(engine, reference)
    lowest, wrong, stray = compare(page, wanted, lines)
    if broken:
        ok = bool(wrong)
        note = f"{len(wrong)} words drawn wrong"
    else:
        written = "".join("".join(line) for line in lines).replace(SOFT_HYPHEN, "")
        # The engines read Symbol and ZapfDingbats as Greek letters and signs.
        copied = font in OWN_ENCODING or "".join(text.split()) == "".join(written.split())
        ok = not wrong and stray <= 20 and copied
        notes = [f"drawn wrong: {' '.join(wrong)}"] * bool(wrong)
        notes += [f"{stray} pixels drawn where nothing should be"] * (stray > 20)
        notes += [f"the text is {text!r}"] * (not copied)
        note = "; ".join(notes) or f"{sum(map(len, lines))} words right"
    title = f"{font}, {broken}" if broken else font
    print(f"{'PASS' if ok else 'FAIL'}  {title}, {engine}: lowest overlap {lowest:.2f}, {note}")
    return ok


def main():
    self_test = "--self-test" in sys.argv
    [out] = [Path(arg) for arg in sys.argv[1:] if arg != "--self-test"]
    print(f"pypdfium2 {PYPDFIUM_INFO}, PDFium {PDFIUM_INFO}, pdf.js {node('version')}")
    fonts = documents(out)
    assert set(fonts) == set(WIDTHS), "a standard font has no document"
    jobs = []
    for font, lines in fonts.items():
        write_reference(font, lines, out / f"{font}-reference.pdf")
        for broken in BROKEN if self_test else [None]:
            if broken:
                BROKEN[broken](font, out / f"{font}.pdf", out / f"{font}-{broken}.pdf")
        # One engine draws one file at a time under one name, so a font is one job.
        jobs.append((font, lines, list(BROKEN) if self_test else [None]))

    def run(job):
        font, lines, kinds = job
        return [check(out, font, lines, engine, kind) for kind in kinds for engine in ("PDFium", "pdf.js")]

    with ThreadPoolExecutor(4) as pool:
        results = [ok for group in pool.map(run, jobs) for ok in group]
    print(f"{sum(results)} of {len(results)} {'broken documents caught' if self_test else 'documents right'}")
    sys.exit(0 if results and all(results) else 1)


if __name__ == "__main__":
    main()
