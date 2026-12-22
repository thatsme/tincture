"""Records what assistive technology is given for each PDF/UA example, and
fails when it changes.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/reading_check.py              compare with the records
    checks scripts/reading_check.py --update     write the records again

Whether a tag suits its text, and whether the reading order makes sense, takes
a person. That judgement is made on the records in test/fixtures/reading/,
when one is written or changes. They hold each document's tags, in order, with
their text, alternative text, language and attributes, and the text outside
every tag, which is not read aloud.

scripts/matterhorn_check.py proves that a fault changes the record.

The text comes from PDFium and the tags from pikepdf, neither from the library.
"""

import ctypes
import difflib
import io
import sys
from pathlib import Path

import pikepdf
import pypdfium2
import pypdfium2.raw as pdfium
from pikepdf import Array, Dictionary, Name

# The container runs Python isolated, without the script's own directory.
sys.path.insert(0, "scripts")
from ua_check import as_list, documents  # noqa: E402

RECORDS = Path("test/fixtures/reading")
EXAMPLES = "examples/output/"
KEYS = ("/Alt", "/ActualText", "/E", "/Lang", "/ID")


def address(item):
    return ctypes.cast(item, ctypes.c_void_p).value


def artifact_kinds(page):
    """What artifact each piece of text, and each form XObject, on the page
    stands in, in drawing order. PDFium does not give the type."""
    kinds, open_marks = [], []
    forms = page.obj.get("/Resources", Dictionary()).get("/XObject", Dictionary())
    for item in pikepdf.parse_content_stream(page):
        operator = str(item.operator)
        if operator in ("BMC", "BDC"):
            kind = None
            if item.operands[0] == "/Artifact":
                given = item.operands[1] if operator == "BDC" else Dictionary()
                named = [str(given[key])[1:] for key in ("/Type", "/Subtype") if key in given]
                kind = " ".join(named) or "no type"
            open_marks.append(kind)
        elif operator == "EMC" and open_marks:
            open_marks.pop()
        elif operator in ("Tj", "TJ", "'", '"') or (
                operator == "Do" and forms[item.operands[0]].Subtype == "/Form"):
            kinds.append(next((kind for kind in open_marks if kind), "no mark"))
    return kinds


def owners(objects, kinds=None, inherited=None):
    """The marked-content id each text object belongs to, or what artifact it
    is. Text in a form XObject belongs to whatever placed it."""
    drawn = [item for item in objects if pdfium.FPDFPageObj_GetType(item)
             in (pdfium.FPDF_PAGEOBJ_TEXT, pdfium.FPDF_PAGEOBJ_FORM)]
    if kinds is not None and len(kinds) != len(drawn):
        raise SystemExit(f"FAIL  {len(kinds)} pieces drawn, and PDFium sees {len(drawn)}")
    found = {}
    for index, item in enumerate(drawn):
        mine = inherited
        if mine is None:
            mcid = pdfium.FPDFPageObj_GetMarkedContentID(item)
            mine = mcid if mcid >= 0 else kinds[index]
        if pdfium.FPDFPageObj_GetType(item) == pdfium.FPDF_PAGEOBJ_TEXT:
            found[address(item)] = mine
        else:
            found.update(owners([pdfium.FPDFFormObj_GetObject(item, inner)
                                 for inner in range(pdfium.FPDFFormObj_CountObjects(item))],
                                inherited=mine))
    return found


def page_texts(data, pdf):
    """For each page, the text of each marked-content id, and of each kind of
    artifact."""
    pages = []
    document = pypdfium2.PdfDocument(data)
    for page, source in zip(document, pdf.pages, strict=True):
        textpage = page.get_textpage()
        texts, current = {}, "no mark"
        belongs = owners([pdfium.FPDFPage_GetObject(page.raw, index)
                          for index in range(pdfium.FPDFPage_CountObjects(page.raw))],
                         artifact_kinds(source))
        for index in range(textpage.count_chars()):
            character = chr(pdfium.FPDFText_GetUnicode(textpage.raw, index))
            if pdfium.FPDFText_IsGenerated(textpage.raw, index) != 1:
                item = pdfium.FPDFText_GetTextObject(textpage.raw, index)
                current = belongs[address(item)]
            texts[current] = texts.get(current, "") + character
        pages.append({key: " ".join(text.split()) for key, text in texts.items()})
    return pages


def value(item):
    if isinstance(item, Array):
        return "[" + " ".join(value(entry) for entry in item) + "]"
    if isinstance(item, Dictionary):
        return "<" + " ".join(f"{key} {value(item[key])}" for key in sorted(item.keys())) + ">"
    return str(item)


def reading(data):
    """The document as lines: one for each element, its text beneath it."""
    lines = []
    with pikepdf.open(io.BytesIO(data)) as pdf:
        pages = page_texts(data, pdf)
        numbers = {page.obj.objgen: index for index, page in enumerate(pdf.pages)}
        with pdf.open_metadata() as metadata:
            lines.append(f"title: {metadata.get('dc:title')}")
        lines.append(f"language: {pdf.Root.get('/Lang')}")
        lines.append(f"role map: {value(pdf.Root.StructTreeRoot.get('/RoleMap', Dictionary()))}")
        read = set()

        def walk(node, page, depth):
            indent = "  " * depth
            if isinstance(node, Dictionary) and node.get("/Type") == "/OBJR":
                target = node.Obj
                said = target.get("/Contents", target.get("/TU"))
                if said is None and "/Parent" in target:
                    options = [str(key)[1:] for key in target.AP.N.keys() if key != "/Off"]
                    said = f"{target.Parent.get('/TU', '')}, option {' '.join(options)}"
                lines.append(f"{indent}({str(target.Subtype)[1:]} annotation: {said})")
            elif isinstance(node, Dictionary) and "/S" in node:
                page = node.get("/Pg", page)
                extra = [f"{key[1:]}={str(node[key])!r}" for key in KEYS if key in node]
                for attributes in as_list(node.get("/A")):
                    extra += [f"{key[1:]}={value(attributes[key])}"
                              for key in sorted(attributes.keys()) if key != "/O"]
                lines.append(" ".join([indent + str(node.S)[1:], *extra]))
                for kid in as_list(node.get("/K")):
                    walk(kid, page, depth + 1)
            else:
                mcid = int(node.MCID if isinstance(node, Dictionary) else node)
                page = node.get("/Pg", page) if isinstance(node, Dictionary) else page
                number = numbers[page.objgen]
                read.add((number, mcid))
                text = pages[number].get(mcid)
                lines.append(f"{indent}(drawing)" if text is None else f'{indent}"{text}"')

        for kid in as_list(pdf.Root.StructTreeRoot.K):
            walk(kid, None, 0)

    for number, texts in enumerate(pages, start=1):
        for key, text in texts.items():
            if isinstance(key, str) and text:
                lines.append(f'not read, page {number}, artifact of {key}: "{text}"')
            elif isinstance(key, int) and (number - 1, key) not in read:
                lines.append(f'TAGGED BUT NOT IN THE TREE, page {number}: "{text}"')
    return lines


def record(path):
    name = path.removeprefix(EXAMPLES).removesuffix(".pdf").replace("/", "_").replace(" ", "_")
    return RECORDS / f"{name}.txt"


def check():
    failed = False
    expected = {record(path) for path in documents()}
    for path in documents():
        found = reading(Path(path).read_bytes())
        kept = record(path)
        recorded = kept.read_text(encoding="utf-8").splitlines() if kept.exists() else []
        changes = list(difflib.unified_diff(recorded, found, "recorded", "now", lineterm="", n=1))
        blank = [line for line in found if line.strip() == '""']
        print(f"{'FAIL' if changes or blank else 'PASS'}  {path}")
        for line in changes:
            print(f"      {line}")
        if blank:
            print(f"      {len(blank)} tagged text(s) of nothing but spaces")
        failed = failed or bool(changes or blank)
    for stale in sorted(set(RECORDS.glob("*.txt")) - expected):
        print(f"FAIL  {stale.as_posix()} is the record of no document")
        failed = True
    return failed


def update():
    RECORDS.mkdir(parents=True, exist_ok=True)
    for path in documents():
        text = "\n".join(reading(Path(path).read_bytes())) + "\n"
        record(path).write_text(text, encoding="utf-8", newline="\n")
        print(f"wrote {record(path).as_posix()}")
    return False


if __name__ == "__main__":
    modes = {(): check, ("--update",): update}
    mode = modes.get(tuple(sys.argv[1:]))
    if mode is None:
        raise SystemExit(__doc__)
    sys.exit(1 if mode() else 0)
