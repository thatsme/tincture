r"""Check that rotated text, turned back, looks like the text that is not rotated.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/rotated_text_check.py FILE.pdf
    checks scripts/rotated_text_check.py FILE.pdf --self-test

FILE.pdf comes from scripts/rotated_text.exs: square pages with the same text at
0, 90, 180 and 270 degrees about the middle of the page. PDFium renders each
page, the picture is turned back by the angle, which moves no pixel off the
grid, and is compared with the first page.

Text is drawn a little differently in each direction, so an edge may be off by
one pixel: a dark pixel counts as missing if there is none within one pixel of
it in the other picture. Up to 0.5% of the dark pixels may be missing.

With --self-test the pages are compared without being turned back, and moved by
three pixels, and both have to be found. The exit status is 1 if anything fails.
"""

import sys

import pypdfium2 as pdfium
from PIL import ImageChops, ImageFilter

SCALE = 3
ALLOWED = 0.005


def dark(image):
    return image.convert("L").point(lambda value: 255 if value < 128 else 0)


def count(mask):
    return mask.histogram()[255]


def missing(one, other):
    """The share of dark pixels of either picture that the other does not have."""
    lost = 0
    for a, b in ((one, other), (other, one)):
        near = b.filter(ImageFilter.MaxFilter(3))
        lost += count(ImageChops.subtract(a, near))
    return lost / (count(one) + count(other))


def main(argv):
    doc = pdfium.PdfDocument(argv[1])
    pages = [dark(page.render(scale=SCALE).to_pil()) for page in doc]

    if len(pages) != 4 or count(pages[0]) < 5000:
        print(f"FAIL  {len(pages)} pages with {count(pages[0])} dark pixels on the first")
        return 1

    failed = False
    for number, page in enumerate(pages[1:], start=1):
        angle = 90 * number
        back = page.rotate(-angle)
        if "--self-test" in argv:
            for name, wrong in (("not turned", page), ("moved", ImageChops.offset(back, 3, 0))):
                share = missing(pages[0], wrong)
                found = share > ALLOWED
                failed = failed or not found
                print(f"{'PASS' if found else 'FAIL'}  self-test: {angle} degrees, {name}: "
                      f"{share:.1%} of the dark pixels differ")
        else:
            share = missing(pages[0], back)
            failed = failed or share > ALLOWED
            print(f"{'FAIL' if share > ALLOWED else 'PASS'}  {angle} degrees: "
                  f"{share:.2%} of the dark pixels differ from the text at 0 degrees")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
