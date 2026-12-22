"""Checks the syntax of every example PDF with qpdf, through pikepdf.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/syntax_check.py              check the examples
    checks scripts/syntax_check.py --self-test  prove the check can fail

veraPDF runs only on the examples that claim PDF/A or PDF/UA. This reads all
of them, form and gradient included: the cross-reference table, every object,
and every stream, which has to decompress. A viewer repairs a file with such a
fault without a word, so opening it proves nothing.
"""

import io
import pathlib
import sys

import pikepdf

EXAMPLES = pathlib.Path("examples/output")


def problems(pdf_bytes):
    try:
        with pikepdf.open(io.BytesIO(pdf_bytes)) as pdf:
            return [str(p) for p in pdf.check_pdf_syntax() + pdf.get_warnings()]
    except pikepdf.PdfError as error:
        return [str(error)]


def check():
    paths = sorted(EXAMPLES.rglob("*.pdf"))
    if not paths:
        print(f"FAIL  no PDF in {EXAMPLES}")
        return False

    passed = True
    for path in paths:
        found = problems(path.read_bytes())
        print(f"{'FAIL' if found else 'PASS'}  {path.as_posix()}")
        for problem in found:
            print(f"      {problem}")
        passed = passed and not found
    return passed


def self_test():
    good = (EXAMPLES / "gradient.pdf").read_bytes()
    offset = good.rindex(b"startxref\n") + len(b"startxref\n")
    stream = good.index(b"stream\n") + len(b"stream\n")
    cases = [
        ("undamaged", good, False),
        ("wrong cross-reference offset", good[:offset] + b"9" + good[offset + 1 :], True),
        ("damaged stream", good[: stream + 20] + b"\0" * 40 + good[stream + 60 :], True),
        ("cut short", good[: len(good) // 2], True),
    ]
    passed = True
    for name, data, broken in cases:
        ok = bool(problems(data)) == broken
        print(f"{'PASS' if ok else 'FAIL'}  self-test, {name}")
        passed = passed and ok
    return passed


if __name__ == "__main__":
    if sys.argv[1:] not in ([], ["--self-test"]):
        raise SystemExit(__doc__)
    sys.exit(0 if (self_test() if sys.argv[1:] else check()) else 1)
