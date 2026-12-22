r"""Check the PDF/UA examples for accessibility defects veraPDF passes.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/ua_check.py              check the examples
    checks scripts/ua_check.py --calibrate  compare with the PAC audits
    checks scripts/ua_check.py --self-test  prove each rule can fail

Run it from the repository root. The documents are those the CI workflow
validates as PDF/UA-1, read from its list. Files are read with pikepdf and
PDFium, and share no code with the library. docs/design/ua-check.md gives the reasons and the evidence.

Errors:

1. paint-no-path: a path-painting operator with no path to paint.
2. figure-bbox: a Figure on one page without a /BBox inside that page.
3. placement: an inline element or illustration directly in a grouping
   element without /Placement /Block.
4. no-outline: headings, and no outline to navigate by.
5. marked-content: BMC/BDC and EMC do not balance within a content stream.
6. contrast: text less distinct from what is behind it than WCAG 2 asks, 4.5:1,
   or 3:1 from 18 points up. PDFium gives each character's colour and draws
   the page without its text; the character is held to the median contrast over
   its box, so a rule or a border crossing it does not count. Form fields are
   included.

Advisories, which fail the check unless listed in KNOWN_ADVISORIES. A listed
one that no longer occurs fails too.

7. construct: something Tincture does not write, such as a script, a sound, a
   Ruby element or a CMap of its own. Each brings conditions nothing here
   checks, so its arrival has to fail.
8. association: marked content, or an annotation, that the parent tree does not
   lead back to its own structure element.
9. font: a TrueType font with no Unicode cmap, text it has no glyph for, or a
   licence that forbids embedding.
10. empty: an annotation described by nothing but spaces.
11. note-in-p: a Note inside a P, which PAC reports as poor quality.
12. note-lbl: a Note with no Lbl.
13. note-unreferenced: a Note that no element's /Ref, and no link's structure
   destination, points to. A link to a place on the page is not recognised as
   a reference to the Note drawn there.

A rule that finds nothing to look at in any document fails the check: it
would otherwise pass without having run.

--calibrate reads the examples at three earlier commits, which PAC 2026.1
audited, and requires exactly the findings recorded in CALIBRATION. It needs
those commits, so a shallow clone is not enough.

A pass means the examples keep these rules. It does not mean PAC passes them.
"""
import ctypes
import io
import re
import struct
import subprocess
import sys
from collections import Counter
from pathlib import Path
from statistics import median

import pikepdf
import pypdfium2
import pypdfium2.raw as pdfium
from pikepdf import Array, Dictionary, Name, Operator, Stream

WORKFLOW = Path(".github/workflows/ci.yml")
EXAMPLES = "examples/output/"
SELF_TEST = EXAMPLES + "compliant.pdf"

ERRORS = ("paint-no-path", "figure-bbox", "placement", "no-outline", "marked-content",
          "contrast", "construct", "association", "font", "empty", "note-in-p")
ADVISORIES = ("note-lbl", "note-unreferenced")
KNOWN_ADVISORIES = {
    "compliant.pdf": Counter({"note-lbl": 1, "note-unreferenced": 1}),
}

# ISO 32000-1 14.8.4.2, 14.8.4.4 and 14.8.4.5.
GROUPING = {"Document", "Part", "Art", "Sect", "Div"}
INLINE = {"Span", "Quote", "Note", "Reference", "BibEntry", "Code", "Link", "Annot",
          "Ruby", "Warichu", "Figure", "Formula", "Form"}
HEADINGS = {"H", "H1", "H2", "H3", "H4", "H5", "H6"}

# ISO 32000-1 Tables 59 and 60.
CONSTRUCT = {"m", "l", "c", "v", "y", "h", "re"}
PAINT = {"S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n"}

FOOTNOTE = {"note-lbl": 1, "note-unreferenced": 1}
MAIN = "linked/Main-report.pdf"
APPENDIX = "linked/Attached documents/Appendix-A.pdf"
CALIBRATION = {
    "347fb9b": {
        "compliant.pdf": {"paint-no-path": 1, "figure-bbox": 1, "placement": 3,
                          "no-outline": 1, **FOOTNOTE},
        "accessible.pdf": {"paint-no-path": 7, "figure-bbox": 1, "placement": 1,
                           "no-outline": 1},
        "archival.pdf": {"paint-no-path": 2, "placement": 1, "no-outline": 1},
        MAIN: {"placement": 4, "no-outline": 1},
        APPENDIX: {"no-outline": 1},
    },
    "7e00fa2": {
        "compliant.pdf": {"figure-bbox": 1, "placement": 3, "no-outline": 1, **FOOTNOTE},
        "accessible.pdf": {"figure-bbox": 1, "placement": 1, "no-outline": 1},
        "archival.pdf": {"placement": 1, "no-outline": 1},
        MAIN: {"placement": 4, "no-outline": 1},
        APPENDIX: {"no-outline": 1},
    },
    "4a75f1e": {
        "compliant.pdf": FOOTNOTE,
        "accessible.pdf": {},
        "archival.pdf": {},
        MAIN: {},
        APPENDIX: {},
    },
}


def as_list(value):
    if value is None:
        return []
    return list(value) if isinstance(value, Array) else [value]


def is_element(value):
    return isinstance(value, Dictionary) and "/S" in value


def children(element):
    return [kid for kid in as_list(element.get("/K")) if is_element(kid)]


def structure(pdf):
    """Every structure element as (type, element, parent type), in order."""
    root = pdf.Root.get("/StructTreeRoot")
    if root is None:
        return []
    roles = root.get("/RoleMap", {})

    def standard(name):
        seen = set()
        while name in roles and name not in seen:
            seen.add(name)
            name = str(roles[name])
        return name[1:]

    found = []
    pending = [(kid, None) for kid in reversed(children(root))]
    while pending:
        element, parent = pending.pop()
        kind = standard(str(element.S))
        found.append((kind, element, parent))
        pending.extend((kid, kind) for kid in reversed(children(element)))
    return found


def layout(element):
    entries = {}
    for attributes in as_list(element.get("/A")):
        if isinstance(attributes, Dictionary) and attributes.get("/O") == "/Layout":
            entries.update((key, attributes[key]) for key in attributes.keys())
    return entries


def pages_of(element):
    """The pages an element and its descendants name, by object number."""
    pages = {}
    pending = [element]
    while pending:
        node = pending.pop()
        if "/Pg" in node:
            pages[node.Pg.objgen] = node.Pg
        pending.extend(kid for kid in as_list(node.get("/K")) if isinstance(kid, Dictionary))
    return list(pages.values())


def bbox_problem(element):
    pages = pages_of(element)
    if len(pages) > 1:
        return None
    box = layout(element).get("/BBox")
    if box is None:
        return "no /BBox"
    try:
        left, bottom, right, top = (float(edge) for edge in box)
    except (TypeError, ValueError):
        return "a /BBox that is not four numbers"
    if not (left < right and bottom < top):
        return "an empty /BBox"
    if pages:
        x0, y0, x1, y1 = (float(edge) for edge in pikepdf.Page(pages[0]).mediabox)
        if left < x0 or bottom < y0 or right > x1 or top > y1:
            return "a /BBox outside its page"
    return None


def referenced_notes(pdf, elements):
    """The object numbers that a /Ref or a link's structure destination names."""
    targets = set()
    for _kind, element, _parent in elements:
        targets.update(target.objgen for target in as_list(element.get("/Ref")))
    for page in pdf.pages:
        for annotation in as_list(page.get("/Annots")):
            action = annotation.get("/A")
            if isinstance(action, Dictionary) and "/SD" in action:
                targets.add(as_list(action.SD)[0].objgen)
    return targets


def content_streams(pdf):
    """Each page's content and each form XObject, appearances included."""
    for number, page in enumerate(pdf.pages, start=1):
        yield f"page {number}", page
    for item in pdf.objects:
        if isinstance(item, Stream) and item.get("/Subtype") == "/Form":
            yield f"form XObject {item.objgen[0]}", item


def luminance(colour):
    channels = [value / 255 for value in colour]
    red, green, blue = (value / 12.92 if value <= 0.03928 else ((value + 0.055) / 1.055) ** 2.4
                        for value in channels)
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue


def contrast(one, other):
    """WCAG 2's contrast ratio of two sRGB colours, 1 to 21."""
    darker, lighter = sorted((luminance(one), luminance(other)))
    return (lighter + 0.05) / (darker + 0.05)


def hide_text(objects):
    for item in objects:
        kind = pdfium.FPDFPageObj_GetType(item)
        if kind == pdfium.FPDF_PAGEOBJ_TEXT:
            pdfium.FPDFTextObj_SetTextRenderMode(item, pdfium.FPDF_TEXTRENDERMODE_INVISIBLE)
        elif kind == pdfium.FPDF_PAGEOBJ_FORM:
            hide_text([pdfium.FPDFFormObj_GetObject(item, index)
                       for index in range(pdfium.FPDFFormObj_CountObjects(item))])


def characters(textpage):
    """Each visible character: itself, its colour with alpha, size and box."""
    for index in range(textpage.count_chars()):
        character = chr(pdfium.FPDFText_GetUnicode(textpage.raw, index))
        if character.isspace() or pdfium.FPDFText_IsGenerated(textpage.raw, index) == 1:
            continue
        channels = [ctypes.c_uint() for _ in range(4)]
        pdfium.FPDFText_GetFillColor(textpage.raw, index, *channels)
        yield (character, tuple(channel.value for channel in channels),
               pdfium.FPDFText_GetFontSize(textpage.raw, index), textpage.get_charbox(index))


def low_contrast(data):
    """Runs of text with too little contrast, and how many characters were read."""
    scale = 2
    findings = []
    read = 0
    document = pypdfium2.PdfDocument(data)
    for number in range(len(document)):
        page = document[number]
        pdfium.FPDFPage_Flatten(page.raw, pdfium.FLAT_NORMALDISPLAY)
        page.close()
        page = document[number]
        found = list(characters(page.get_textpage()))
        hide_text([pdfium.FPDFPage_GetObject(page.raw, index)
                   for index in range(pdfium.FPDFPage_CountObjects(page.raw))])
        image = page.render(scale=scale, may_draw_forms=False).to_pil().convert("RGB")
        pixels = image.load()
        height = page.get_height()
        run = None

        for character, (red, green, blue, alpha), size, (left, bottom, right, top) in found:
            read += 1
            ratios = []
            for x in range(max(0, int(left * scale)), min(image.width, int(right * scale) + 1)):
                for y in range(max(0, int((height - top) * scale)),
                               min(image.height, int((height - bottom) * scale) + 1)):
                    behind = pixels[x, y]
                    drawn = [round(ink * alpha / 255 + under * (1 - alpha / 255))
                             for ink, under in zip((red, green, blue), behind)]
                    ratios.append(contrast(drawn, behind))
            # Off the page: nothing to see, and nothing to measure.
            low = ratios and median(ratios) < (3 if size >= 18 else 4.5)
            if low and run:
                run[0] += character
                run[1] = min(run[1], median(ratios))
            elif low:
                run = [character, median(ratios)]
                findings.append((number + 1, run))
            else:
                run = None
    return [("contrast", f"page {page}: {text!r}, {ratio:.2f}:1")
            for page, (text, ratio) in findings], read


STRUCTURE_TYPES = GROUPING | HEADINGS | INLINE - {"Annot", "BibEntry", "Ruby", "Warichu"} | {
    "BlockQuote", "Caption", "Index", "L", "LBody", "LI", "Lbl", "P", "TBody", "TD", "TFoot",
    "TH", "THead", "TOC", "TOCI", "TR", "Table"}
ACTIONS = {"/URI", "/GoTo", "/GoToR", "/ResetForm", "/SubmitForm"}


def constructs(pdf, elements):
    """Everything in the file that Tincture does not write, by name."""
    root = pdf.Root
    if root.StructTreeRoot.get("/RoleMap"):
        yield "a role map"
    for kind in sorted({kind for kind, _element, _parent in elements} - STRUCTURE_TYPES):
        yield f"a {kind} element"
    for key in ("/OCProperties", "/Threads", "/AA"):
        if key in root:
            yield f"{key} in the catalog"
    if "/JavaScript" in root.get("/Names", {}):
        yield "a script in the name tree"
    if "/XFA" in root.get("/AcroForm", {}):
        yield "an XFA form"
    if "/OpenAction" in root and isinstance(root.OpenAction, Dictionary):
        if root.OpenAction.get("/S") not in ACTIONS:
            yield "an opening action"

    for page in pdf.pages:
        for key in ("/B", "/AA"):
            if key in page:
                yield f"{key} in a page"
        for annotation in as_list(page.get("/Annots")):
            if annotation.Subtype not in ("/Link", "/Widget"):
                yield f"a {str(annotation.Subtype)[1:]} annotation"
            if "/AA" in annotation:
                yield "an annotation with further actions"
            action = annotation.get("/A")
            if isinstance(action, Dictionary):
                if action.get("/S") not in ACTIONS:
                    yield f"a {str(action.get('/S'))[1:]} action"
                if action.get("/IsMap"):
                    yield "an image map"

    for where, stream in content_streams(pdf):
        for item in pikepdf.parse_content_stream(stream):
            if str(item.operator) == "Tr" and int(item.operands[0]) in (3, 7):
                yield f"invisible text on {where}"
            if (str(item.operator) == "BDC" and where.startswith("form")
                    and isinstance(item.operands[1], Dictionary) and "/MCID" in item.operands[1]):
                yield f"tagged content in {where}"

    for item in pdf.objects:
        if isinstance(item, Stream) and item.get("/Subtype") == "/Form" and "/Ref" in item:
            yield "a reference XObject"
        if not isinstance(item, Dictionary) or isinstance(item, Stream):
            continue
        if item.get("/Subtype") == "/Type0":
            if item.get("/Encoding") not in ("/Identity-H", "/Identity-V"):
                yield "a CMap of its own"
        if item.get("/Subtype") == "/Type1" and "/FontDescriptor" in item:
            yield "an embedded Type 1 font"


def associations(pdf, elements):
    """The content whose way back through the parent tree is wrong, and how
    many pieces were followed."""
    tree = {}
    pending = [pdf.Root.StructTreeRoot.get("/ParentTree", Dictionary())]
    while pending:
        node = pending.pop()
        numbers = as_list(node.get("/Nums"))
        tree.update({int(key): entry for key, entry in zip(numbers[::2], numbers[1::2])})
        pending.extend(as_list(node.get("/Kids")))

    wrong, followed = [], 0
    for kind, element, _parent in elements:
        for kid in as_list(element.get("/K")):
            if is_element(kid):
                continue
            followed += 1
            where = f"{kind}, object {element.objgen[0]}"
            if isinstance(kid, Dictionary) and "/Obj" in kid:
                back = tree.get(int(kid.Obj.get("/StructParent", -1)))
            else:
                direct = not isinstance(kid, Dictionary)
                owner = element.get("/Pg") if direct else kid.get("/Stm", kid.get("/Pg"))
                mcid = int(kid if direct else kid.MCID)
                entries = as_list(tree.get(int((owner or {}).get("/StructParents", -1))))
                back = entries[mcid] if mcid < len(entries) else None
            if not isinstance(back, Dictionary) or back.objgen != element.objgen:
                wrong.append(where)
    return wrong, followed


def tables(program):
    count = struct.unpack(">H", program[4:6])[0]
    found = {}
    for index in range(count):
        tag, _sum, offset, length = struct.unpack(">4sIII", program[12 + 16 * index:28 + 16 * index])
        found[tag] = program[offset:offset + length]
    return found


def characters_with_glyphs(cmap):
    """The characters a font's (3, 1) cmap maps, or None if it has none."""
    for index in range(struct.unpack(">H", cmap[2:4])[0]):
        platform, encoding, offset = struct.unpack(">HHI", cmap[4 + 8 * index:12 + 8 * index])
        if (platform, encoding) != (3, 1):
            continue
        table = cmap[offset:]
        if struct.unpack(">H", table[:2])[0] != 4:
            raise SystemExit("FAIL  a (3, 1) cmap that is not in format 4: teach ua_check.py")
        half = struct.unpack(">H", table[6:8])[0] // 2
        words = struct.unpack(f">{len(table) // 2}H", table[:len(table) // 2 * 2])
        ends, starts = words[7:7 + half], words[8 + half:8 + 2 * half]
        deltas, offsets = words[8 + 2 * half:8 + 3 * half], words[8 + 3 * half:8 + 4 * half]
        mapped = set()
        for part in range(half):
            for code in range(starts[part], ends[part] + 1):
                glyph = code
                if offsets[part]:
                    place = 8 + 3 * half + part + offsets[part] // 2 + code - starts[part]
                    glyph = words[place] if place < len(words) else 0
                    if glyph == 0:
                        continue
                if (glyph + deltas[part]) & 0xFFFF:
                    mapped.add(code)
        return mapped
    return None


def shown_codes(pdf):
    """The single-byte codes each simple font shows, by the font's object."""
    shown = {}
    for page in pdf.pages:
        fonts = page.obj.get("/Resources", Dictionary()).get("/Font", Dictionary())
        current = None
        for item in pikepdf.parse_content_stream(page):
            operator = str(item.operator)
            if operator == "Tf":
                current = fonts[item.operands[0]]
            elif operator in ("Tj", "TJ") and current is not None:
                texts = as_list(item.operands[0])
                for text in texts:
                    if isinstance(text, pikepdf.String):
                        shown.setdefault(current.objgen, set()).update(bytes(text))
    return shown


def font_problems(pdf):
    """What is wrong with each embedded TrueType font, and how many there are."""
    problems, seen = [], 0
    shown = shown_codes(pdf)
    for font in pdf.objects:
        if not isinstance(font, Dictionary) or font.get("/Subtype") not in (
                "/TrueType", "/CIDFontType2"):
            continue
        descriptor = font.get("/FontDescriptor", Dictionary())
        if "/FontFile2" not in descriptor:
            continue
        seen += 1
        where = f"{str(font.BaseFont)[1:]}, object {font.objgen[0]}"
        program = tables(descriptor.FontFile2.read_bytes())
        # OS/2 fsType: 2 forbids embedding, unless 4 or 8 also allows some.
        permissions = struct.unpack(">H", program[b"OS/2"][8:10])[0] if b"OS/2" in program else 0
        if permissions & 0xF == 2:
            problems.append(f"{where}: its licence forbids embedding")
        if font.Subtype != "/TrueType" or int(descriptor.get("/Flags", 0)) & 4:
            continue
        mapped = characters_with_glyphs(program.get(b"cmap", b"\0\0\0\0"))
        if mapped is None:
            problems.append(f"{where}: no Unicode cmap")
            continue
        encoding = font.get("/Encoding")
        differences = {}
        if isinstance(encoding, Dictionary):
            code = 0
            for entry in as_list(encoding.get("/Differences")):
                if isinstance(entry, Name):
                    differences[code] = str(entry)[1:]
                    code += 1
                else:
                    code = int(entry)
        for code in sorted(shown.get(font.objgen, ())):
            if code in differences:
                problems.append(f"{where}: code {code} is renamed {differences[code]}, which "
                                "Tincture does not write")
            elif ord(bytes([code]).decode("cp1252", "replace")) not in mapped:
                problems.append(f"{where}: no glyph for code {code}")
    return problems, seen


def check(source):
    """The findings, as (rule, where), and how many things each rule saw."""
    data = source.read() if hasattr(source, "read") else Path(source).read_bytes()
    findings, seen = check_structure(io.BytesIO(data))
    low, read = low_contrast(data)
    seen["contrast"] = read
    return findings + low, seen


def check_structure(source):
    findings = []
    seen = Counter()
    with pikepdf.open(source) as pdf:
        elements = structure(pdf)
        seen["construct"] += len(elements)
        findings.extend(("construct", what) for what in sorted(set(constructs(pdf, elements))))
        wrong, seen["association"] = associations(pdf, elements)
        findings.extend(("association", where) for where in wrong)
        problems, seen["font"] = font_problems(pdf)
        findings.extend(("font", problem) for problem in problems)
        for page in pdf.pages:
            for annotation in as_list(page.get("/Annots")):
                said = annotation.get("/Contents", annotation.get("/TU"))
                if said is not None:
                    seen["empty"] += 1
                    if not str(said).strip():
                        findings.append(("empty", f"annotation, object {annotation.objgen[0]}"))
        referenced = referenced_notes(pdf, elements)

        for kind, element, parent in elements:
            where = f"{kind}, object {element.objgen[0]}"
            if kind == "Figure":
                seen["figure-bbox"] += 1
                problem = bbox_problem(element)
                if problem:
                    findings.append(("figure-bbox", f"{where}: {problem}"))
            if kind in INLINE and parent in GROUPING:
                seen["placement"] += 1
                if layout(element).get("/Placement") != "/Block":
                    findings.append(("placement", f"{where}, in {parent}"))
            if kind == "Note":
                seen["note-in-p"] += 1
                if parent == "P":
                    findings.append(("note-in-p", where))
                seen["note-lbl"] += 1
                seen["note-unreferenced"] += 1
                if not any(str(kid.S) == "/Lbl" for kid in children(element)):
                    findings.append(("note-lbl", where))
                if element.objgen not in referenced:
                    findings.append(("note-unreferenced", where))

        if any(kind in HEADINGS for kind, _element, _parent in elements):
            seen["no-outline"] += 1
            if "/First" not in pdf.Root.get("/Outlines", {}):
                findings.append(("no-outline", "headings, and no outline"))

        for where, stream in content_streams(pdf):
            path = False
            depth = 0
            for index, item in enumerate(pikepdf.parse_content_stream(stream), start=1):
                operator = str(item.operator)
                if operator in CONSTRUCT:
                    path = True
                elif operator in PAINT:
                    seen["paint-no-path"] += 1
                    if not path:
                        findings.append(("paint-no-path",
                                         f"{where}, operator {index}: {operator}"))
                    path = False
                elif operator in ("BMC", "BDC"):
                    seen["marked-content"] += 1
                    depth += 1
                elif operator == "EMC":
                    if depth == 0:
                        findings.append(("marked-content",
                                         f"{where}, operator {index}: EMC closes nothing"))
                    else:
                        depth -= 1
            if depth:
                findings.append(("marked-content", f"{where}: {depth} left open"))
    return findings, seen


def counts(findings):
    return Counter(rule for rule, _where in findings)


def documents():
    """The ones validated as PDF/UA-1, so a new one cannot be left out."""
    names = re.findall(r"^ *ua1 (.+)$", WORKFLOW.read_text(encoding="utf-8"), re.M)
    if not names:
        raise SystemExit(f"FAIL  no PDF/UA-1 document found in {WORKFLOW}")
    return [f"{EXAMPLES}{name}.pdf" for name in names]


def check_examples():
    failed = False
    seen = Counter()
    names = documents()

    for path in names:
        name = path.removeprefix(EXAMPLES)
        findings, looked_at = check(path)
        seen += looked_at
        known = KNOWN_ADVISORIES.get(name, Counter())
        found = counts(findings)
        bad = {rule for rule in ERRORS if found[rule]}
        bad |= {rule for rule in ADVISORIES if found[rule] != known[rule]}

        print(f"{'FAIL' if bad else 'PASS'}  {name}")
        for rule, where in findings:
            print(f"      {rule}: {where}{'' if rule in bad else ' (known advisory)'}")
        for rule in sorted(bad):
            if found[rule] < known[rule]:
                print(f"      {rule}: {known[rule]} known, {found[rule]} found; "
                      "update KNOWN_ADVISORIES")
        failed = failed or bool(bad)

    for rule in ERRORS + ADVISORIES:
        print(f"{'PASS' if seen[rule] else 'FAIL'}  {rule}: looked at {seen[rule]}, "
              f"in {len(names)} documents")
        failed = failed or not seen[rule]
    return failed


def calibrate():
    failed = False
    for commit, files in CALIBRATION.items():
        for name, expected in files.items():
            result = subprocess.run(["git", "show", f"{commit}:{EXAMPLES}{name}"],
                                    capture_output=True)
            if result.returncode != 0:
                print(f"FAIL  {commit} {name}: {result.stderr.decode().strip()}")
                failed = True
                continue
            found = counts(check(io.BytesIO(result.stdout))[0])
            same = found == Counter(expected)
            print(f"{'PASS' if same else 'FAIL'}  {commit} {name}: {dict(found) or 'nothing'}"
                  + ("" if same else f", expected {dict(expected) or 'nothing'}"))
            failed = failed or not same
    return failed


def first(pdf, wanted):
    return next(element for kind, element, _parent in structure(pdf) if kind == wanted)


def append(operator):
    def change(pdf):
        page = pdf.pages[0]
        items = list(pikepdf.parse_content_stream(page)) + [([], Operator(operator))]
        page.Contents = pdf.make_stream(pikepdf.unparse_content_stream(items))
    return change


def pale_text(pdf):
    """Draws the first text of the page in pale grey, and what follows as before."""
    page = pdf.pages[0]
    items = list(pikepdf.parse_content_stream(page))
    shown = next(i for i, item in enumerate(items) if str(item.operator) in ("Tj", "TJ"))
    colour = next(item for item in reversed(items[:shown]) if str(item.operator) in ("rg", "g"))
    pale = ([pikepdf.Object.parse(b"0.93")], Operator("g"))
    items[shown:shown + 1] = [pale, items[shown], colour]
    page.Contents = pdf.make_stream(pikepdf.unparse_content_stream(items))


def drop_layout(key):
    def change(pdf):
        for attributes in as_list(first(pdf, "Figure").A):
            if key in attributes:
                del attributes[key]
    return change


def drop_outline(pdf):
    del pdf.Root["/Outlines"]


def add_label(pdf):
    note = first(pdf, "Note")
    label = pdf.make_indirect(Dictionary(Type=Name.StructElem, S=Name.Lbl, P=note))
    note.K = Array([label, *as_list(note.K)])


def add_reference(pdf):
    first(pdf, "P").Ref = Array([first(pdf, "Note")])


def swap_text(pdf):
    """Gives two cells each other's text, and leaves the parent tree as it was."""
    cells = [element for kind, element, _parent in structure(pdf) if kind == "TD"]
    cells[0].K, cells[1].K = cells[1].K, cells[0].K


def describe_with_spaces(pdf):
    pdf.pages[0].Annots[0].Contents = pikepdf.String("  ")


def note_into_paragraph(pdf):
    note, paragraph = first(pdf, "Note"), first(pdf, "P")
    note.P.K = Array([kid for kid in note.P.K
                      if not (is_element(kid) and kid.objgen == note.objgen)])
    paragraph.K = Array([*as_list(paragraph.K), note])
    note.P = paragraph


def self_test():
    """One change per rule: a break adds that finding alone, a repair of the
    footnote removes that advisory alone."""
    changes = [
        ("paint-no-path", append("S"), 1),
        ("figure-bbox", drop_layout("/BBox"), 1),
        ("placement", drop_layout("/Placement"), 1),
        ("no-outline", drop_outline, 1),
        ("marked-content", append("EMC"), 1),
        ("contrast", pale_text, 1),
        ("association", swap_text, 2),
        ("empty", describe_with_spaces, 1),
        ("note-in-p", note_into_paragraph, 1),
        ("note-lbl", add_label, -1),
        ("note-unreferenced", add_reference, -1),
    ]
    before = counts(check(SELF_TEST)[0])
    failed = False

    for rule, change, step in changes:
        copy = io.BytesIO()
        with pikepdf.open(SELF_TEST) as pdf:
            change(pdf)
            pdf.save(copy)
        copy.seek(0)
        after = counts(check(copy)[0])
        expected = Counter(before)
        expected[rule] += step
        same = +expected == +after
        print(f"{'PASS' if same else 'FAIL'}  self-test: {rule} "
              f"{'is found' if step > 0 else 'is cleared'}, and nothing else changes"
              + ("" if same else f": expected {dict(+expected)}, found {dict(after)}"))
        failed = failed or not same
    return failed


def main(argv):
    modes = {(): check_examples, ("--calibrate",): calibrate, ("--self-test",): self_test}
    mode = modes.get(tuple(argv[1:]))
    if mode is None:
        print("usage: ua_check.py [--calibrate | --self-test]", file=sys.stderr)
        return 2
    return 1 if mode() else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
