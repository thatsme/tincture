r"""Check the text two PDF engines extract from the committed examples: PDFium
(Chrome, Edge), through pypdfium2, and pdf.js (Firefox), through
scripts/viewer_pdfjs.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/text_check.py              check every example
    checks scripts/text_check.py --self-test  prove the check can fail
    checks scripts/text_check.py --write      write the expected text

Run it from the repository root.

Each PDF under examples/output has its expected text in
test/expected_text, under the same relative path with .txt added. Form
fields and other annotations are flattened into the page first, in a copy
under tmp/text_check, so the text of their appearances is read as well. Both
engines must then give the expected text, page by page. An example with no
expected text fails, and so does expected text with no example.

White space is ignored: a PDF need not store spaces or line ends, and each
engine infers its own. A lost space between two words is therefore not seen.

--write takes the text from PDFium, and refuses a file where pdf.js reads
anything else. Its diff has to be read before it is committed: the check
compares later output with these files and nothing else.

This does not stand in for Acrobat Reader where it is stricter. Reader
discards a whole ToUnicode map when one line of it crosses a block of 256
codes, and both engines here read such a map without complaint.
test/tincture/to_unicode_ranges_test.exs checks that rule.
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

import pikepdf
import pypdfium2 as pdfium
from pypdfium2.version import PDFIUM_INFO, PYPDFIUM_INFO

EXAMPLES = Path("examples/output")
EXPECTED = Path("test/expected_text")
WORK = Path("tmp/text_check")
PDFJS = "scripts/viewer_pdfjs/pdfjs.mjs"
SELF_TEST = Path("archival_form.pdf")
PAGE_BREAK = "\f\n"


def node(*args):
    command = ["node", PDFJS, *args]
    result = subprocess.run(command, capture_output=True, text=True, encoding="utf-8")
    if result.returncode != 0:
        raise RuntimeError(f"pdf.js {args[0]} failed: {result.stderr.strip()}")
    return result.stdout.strip()


def flatten(source, target, change=None):
    target.parent.mkdir(parents=True, exist_ok=True)
    with pikepdf.open(source) as pdf:
        if change:
            change(pdf)
        pdf.flatten_annotations("screen")
        pdf.save(target)


def pdfium_pages(path):
    doc = pdfium.PdfDocument(path)
    try:
        pages = [doc[i].get_textpage().get_text_range() for i in range(len(doc))]
    finally:
        doc.close()
    # PDFium puts a word divided at the end of a line together, and U+FFFE where
    # its hyphen was, for an added hyphen and for one of the text alike.
    return [page.replace("\r\n", "\n").replace("\ufffe", "-") for page in pages]


def pdfjs_pages(paths):
    """Every file in one run of Node: {path: [page text, ...]}."""
    names = [path.as_posix() for path in paths]
    read = json.loads(node("text", *names))
    return {path: read[name] for path, name in zip(paths, names)}


def bare(text):
    return re.sub(r"\s+", "", text)


def difference(expected, actual):
    """The first difference between two lists of pages, or None."""
    if len(expected) != len(actual):
        return f"{len(expected)} pages expected, {len(actual)} read"

    for number, (want, got) in enumerate(zip(expected, actual), start=1):
        want, got = bare(want), bare(got)
        if want != got:
            at = len(os.path.commonprefix([want, got]))
            start = max(at - 15, 0)
            return (f"page {number}, character {at + 1}: expected "
                    f"{ascii(want[start:at + 25])}, read {ascii(got[start:at + 25])}")
    return None


def expected_path(name):
    return EXPECTED / f"{name.as_posix()}.txt"


def read_expected(name):
    return expected_path(name).read_text(encoding="utf-8").split(PAGE_BREAK)


def examples():
    names = sorted(path.relative_to(EXAMPLES) for path in EXAMPLES.rglob("*.pdf"))
    if not names:
        sys.exit(f"no PDF under {EXAMPLES.as_posix()}: run from the repository root")
    return names


def extract(names):
    copies = [WORK / name for name in names]
    for name, copy in zip(names, copies):
        flatten(EXAMPLES / name, copy)
    pdfjs = pdfjs_pages(copies)
    return {name: {"PDFium": pdfium_pages(copy), "pdf.js": pdfjs[copy]}
            for name, copy in zip(names, copies)}


def check():
    names = examples()
    failed = False

    for path in sorted(EXPECTED.rglob("*.txt")):
        name = path.relative_to(EXPECTED).with_suffix("")
        if name not in names:
            print(f"FAIL  {path.as_posix()}: no such example")
            failed = True

    for name, engines in extract(names).items():
        if not expected_path(name).exists():
            print(f"FAIL  {name.as_posix()}: no {expected_path(name).as_posix()}")
            failed = True
            continue
        for engine, pages in engines.items():
            problem = difference(read_expected(name), pages)
            print(f"{'FAIL' if problem else 'PASS'}  {name.as_posix()}  {engine}"
                  + (f": {problem}" if problem else ""))
            failed = failed or problem is not None
    return failed


def write():
    failed = False
    for name, engines in extract(examples()).items():
        problem = difference(engines["PDFium"], engines["pdf.js"])
        if problem:
            print(f"FAIL  {name.as_posix()}: pdf.js differs from PDFium: {problem}")
            failed = True
            continue
        target = expected_path(name)
        target.parent.mkdir(parents=True, exist_ok=True)
        pages = ("\n".join(line.rstrip() for line in page.split("\n")).rstrip("\n") + "\n"
                 for page in engines["PDFium"])
        target.write_text(PAGE_BREAK.join(pages), encoding="utf-8", newline="\n")
        print(f"wrote {target.as_posix()}")
    return failed


def shift_to_unicode(pdf):
    """Every bfrange line maps to the character after the right one."""
    lines = 0

    def shifted(match):
        nonlocal lines
        lines += 1
        digits = match[2]
        return match[1] + b"<%0*X>" % (len(digits), int(digits, 16) + 1)

    for font in pdf.objects:
        if isinstance(font, pikepdf.Dictionary) and "/ToUnicode" in font:
            cmap = font["/ToUnicode"]
            cmap.write(re.sub(rb"(<[0-9A-F]+> <[0-9A-F]+> )<([0-9A-F]+)>",
                              shifted, cmap.read_bytes()))
    if not lines:
        raise RuntimeError("the self-test's document has no bfrange line")


def drop_field_appearance(pdf):
    """The first text field with a value loses its appearance."""
    for page in pdf.pages:
        for annot in page.get("/Annots", []):
            if annot.get("/FT") == "/Tx" and str(annot.get("/V", "")) and "/AP" in annot:
                del annot["/AP"]
                return
    raise RuntimeError("the self-test's document has no text field with a value")


def self_test():
    faults = {"wrong ToUnicode": shift_to_unicode, "lost field text": drop_field_appearance}
    copies = {fault: WORK / "self-test" / f"{fault.replace(' ', '-')}.pdf" for fault in faults}
    for fault, change in faults.items():
        flatten(EXAMPLES / SELF_TEST, copies[fault], change)
    pdfjs = pdfjs_pages(list(copies.values()))
    expected = read_expected(SELF_TEST)
    failed = False

    for fault, copy in copies.items():
        for engine, pages in {"PDFium": pdfium_pages(copy), "pdf.js": pdfjs[copy]}.items():
            caught = difference(expected, pages) is not None
            print(f"{'PASS' if caught else 'FAIL'}  self-test: {fault} is "
                  f"{'caught' if caught else 'not caught'} through {engine}")
            failed = failed or not caught
    return failed


def main(argv):
    modes = {(): check, ("--self-test",): self_test, ("--write",): write}
    mode = modes.get(tuple(argv[1:]))
    if mode is None:
        print("usage: text_check.py [--self-test | --write]", file=sys.stderr)
        return 2
    print(f"pypdfium2 {PYPDFIUM_INFO}, PDFium {PDFIUM_INFO}, pdf.js {node('version')}")
    return 1 if mode() else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
