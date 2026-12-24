r"""Check that the hyphens at the ends of lines say which of them were added.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/soft_hyphen_check.py              check hyphenated.pdf
    checks scripts/soft_hyphen_check.py --self-test  prove the check can fail

Run it from the repository root.

In a tagged PDF the hyphen of a word divided at the end of a line reads as a soft
hyphen, U+00AD, and one that the text has as U+002D (ISO 32000-1, 14.8.2.2.3).
No veraPDF rule covers this, so a wrong hyphen passes validation.

examples/output/hyphenated.pdf has the same paragraphs in three columns, the
first of them not hyphenated. Read with the soft hyphens taken out and the words
put together, the other two have to give the text of the first, word for word.
pikepdf reads the file, and nothing of the library is used.
"""
import io
import re
import sys
from pathlib import Path

import pikepdf
from pikepdf import Dictionary, Operator, String

DOCUMENT = Path("examples/output/hyphenated.pdf")
COLUMNS = 3
SOFT = "\u00ad"


def character_map(font):
    """The bytes in a code of the font, and what each code reads as: from its
    ToUnicode map, or from WinAnsiEncoding, which a font without one has."""
    if "/ToUnicode" not in font:
        if font.Encoding != "/WinAnsiEncoding":
            raise SystemExit(f"FAIL  a font has neither ToUnicode nor WinAnsiEncoding: {font}")
        return 1, {code: bytes([code]).decode("cp1252", "replace") for code in range(256)}
    source = font.ToUnicode.read_bytes().decode("ascii")
    found = {}
    for block in re.findall(r"beginbfchar(.*?)endbfchar", source, re.S):
        for code, text in re.findall(r"<(\w+)>\s*<(\w+)>", block):
            found[int(code, 16)] = bytes.fromhex(text).decode("utf-16-be")
    for block in re.findall(r"beginbfrange(.*?)endbfrange", source, re.S):
        for first, last, text in re.findall(r"<(\w+)>\s*<(\w+)>\s*<(\w+)>", block):
            start = bytes.fromhex(text).decode("utf-16-be")
            for code in range(int(first, 16), int(last, 16) + 1):
                found[code] = start[:-1] + chr(ord(start[-1]) + code - int(first, 16))
    return 2 if font.Subtype == "/Type0" else 1, found


def lines(data):
    """For each paragraph, by its marked content, its lines: a list of the pieces
    of text in each. The library draws no spaces, so there are none here."""
    found, marks, maps = {}, [], {}
    with pikepdf.open(io.BytesIO(data)) as pdf:
        page = pdf.pages[0]
        for item in pikepdf.parse_content_stream(page):
            operator = str(item.operator)
            if operator in ("BMC", "BDC"):
                given = item.operands[1] if operator == "BDC" else Dictionary()
                marks.append((given.get("/MCID"), given.get("/ActualText")))
            elif operator == "EMC":
                marks.pop()
            elif operator == "Tf":
                name = str(item.operands[0])
                if name not in maps:
                    maps[name] = character_map(page.Resources.Font[name])
                font = maps[name]
            elif operator == "Td":  # The library gives each piece a position of its own.
                y = round(float(item.operands[1]), 2)
            elif operator == "Tj":
                codes = bytes(item.operands[0])
                size, reads = font
                text = "".join(reads[int.from_bytes(codes[at:at + size], "big")]
                               for at in range(0, len(codes), size))
                replacement = next((mark for _, mark in reversed(marks) if mark is not None), None)
                if replacement is not None:
                    if text != "-":
                        raise SystemExit(f"FAIL  {text!r} is replaced with {str(replacement)!r}")
                    text = str(replacement)
                mcid = next(int(mark) for mark, _ in reversed(marks) if mark is not None)
                found.setdefault(mcid, {}).setdefault(y, []).append(text)
    return [[found[mcid][y] for y in sorted(found[mcid], reverse=True)] for mcid in sorted(found)]


def read(paragraph):
    """The letters of a paragraph, and how many lines end in each hyphen."""
    letters, soft, hard = "", 0, 0
    for index, line in enumerate(paragraph):
        text = "".join(line)
        if SOFT in text[:-1] or (SOFT in text and index == len(paragraph) - 1):
            raise SystemExit(f"FAIL  a soft hyphen is not at the end of a line: {text!r}")
        if text.endswith(SOFT):
            soft, text = soft + 1, text[:-1]
        elif text.endswith("-"):
            hard += 1
        letters += text
    return letters, soft, hard


def problems(data):
    # A heading is one line, and each paragraph of these columns has several.
    texts = [read(paragraph) for paragraph in lines(data) if len(paragraph) > 1]
    if not texts or len(texts) % COLUMNS:
        return [f"{len(texts)} paragraphs are not {COLUMNS} columns of the same"], 0, 0
    height = len(texts) // COLUMNS
    plain = texts[:height]
    found = []
    if any(soft for _, soft, _ in plain):
        found.append("the first column has soft hyphens")
    for index, (letters, _, _) in enumerate(texts[height:]):
        if letters != plain[index % height][0]:
            found.append(f"column {index // height + 2}, paragraph {index % height + 1} "
                         f"reads {letters!r}, not {plain[index % height][0]!r}")
    soft, hard = (sum(text[which] for text in texts[height:]) for which in (1, 2))
    if soft == 0 or hard == 0:
        found.append(f"{soft} soft and {hard} hard hyphens end lines, and both have to occur")
    return found, soft, hard


def changed(change):
    """The document with the operators of its page changed."""
    with pikepdf.open(DOCUMENT) as pdf:
        items = change(list(pikepdf.parse_content_stream(pdf.pages[0])))
        pdf.pages[0].Contents = pdf.make_stream(pikepdf.unparse_content_stream(items))
        out = io.BytesIO()
        pdf.save(out)
        return out.getvalue()


def spans(items):
    return [index for index, item in enumerate(items)
            if str(item.operator) == "BDC" and "/ActualText" in item.operands[1]]


def without_mark(items):
    start = spans(items)[0]
    end = next(i for i in range(start, len(items)) if str(items[i].operator) == "EMC")
    return items[:start] + items[start + 1:end] + items[end + 1:]


def as_hard(items):
    start = spans(items)[0]
    mark = Dictionary(ActualText=String("-"))
    items[start] = ([items[start].operands[0], mark], Operator("BDC"))
    return items


def all_unmarked(items):
    while spans(items):
        items = without_mark(items)
    return items


def letter_lost(items):
    start = spans(items)[0]
    end = next(i for i in range(start, len(items)) if str(items[i].operator) == "EMC")
    after = next(i for i in range(end, len(items)) if str(items[i].operator) == "Tj")
    return items[:after] + items[after + 1:]


def self_test():
    failed = False
    for change in (without_mark, as_hard, all_unmarked, letter_lost):
        found = problems(changed(change))[0]
        print(f"{'PASS' if found else 'FAIL'}  self-test: {change.__name__} is "
              f"{'found' if found else 'NOT found'}")
        failed = failed or not found
    if problems(changed(lambda items: items))[0]:
        print("FAIL  self-test: the document written again unchanged is reported")
        failed = True
    return failed


def main():
    if sys.argv[1:] == ["--self-test"]:
        return self_test()
    found, soft, hard = problems(DOCUMENT.read_bytes())
    for line in found:
        print(f"FAIL  {line}")
    if not found:
        print(f"PASS  {DOCUMENT.as_posix()}: {soft} soft and {hard} hard hyphens at the ends "
              "of lines, and the text is that of the column without")
    return bool(found)


if __name__ == "__main__":
    sys.exit(main())
