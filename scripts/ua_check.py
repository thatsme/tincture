r"""Check the PDF/UA examples for accessibility defects veraPDF passes.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/ua_check.py              check the examples
    checks scripts/ua_check.py --calibrate  compare with the PAC audits
    checks scripts/ua_check.py --self-test  prove each rule can fail

Run it from the repository root. The documents are those listed in
scripts/pac_audits.tsv. Files are read with pikepdf and share no code with
the library. docs/design/ua-check.md gives the reasons and the evidence.

Errors:

1. paint-no-path: a path-painting operator with no path to paint.
2. figure-bbox: a Figure on one page without a /BBox inside that page.
3. placement: an inline element or illustration directly in a grouping
   element without /Placement /Block.
4. no-outline: headings, and no outline to navigate by.
5. marked-content: BMC/BDC and EMC do not balance within a content stream.

Advisories, which fail the check unless listed in KNOWN_ADVISORIES. A listed
one that no longer occurs fails too.

6. note-lbl: a Note with no Lbl.
7. note-unreferenced: a Note that no element's /Ref, and no link's structure
   destination, points to. A link to a place on the page is not recognised as
   a reference to the Note drawn there.

A rule that finds nothing to look at in any document fails the check: it
would otherwise pass without having run.

--calibrate reads the examples at three earlier commits, which PAC 2026.1
audited, and requires exactly the findings recorded in CALIBRATION. It needs
those commits, so a shallow clone is not enough.

A pass means the examples keep these rules. It does not mean PAC passes them.
"""
import io
import subprocess
import sys
from collections import Counter
from pathlib import Path

import pikepdf
from pikepdf import Array, Dictionary, Name, Operator, Stream

AUDITS = Path("scripts/pac_audits.tsv")
EXAMPLES = "examples/output/"
SELF_TEST = EXAMPLES + "compliant.pdf"

ERRORS = ("paint-no-path", "figure-bbox", "placement", "no-outline", "marked-content")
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


def check(source):
    """The findings, as (rule, where), and how many things each rule saw."""
    findings = []
    seen = Counter()
    with pikepdf.open(source) as pdf:
        elements = structure(pdf)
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
    lines = AUDITS.read_text(encoding="utf-8").splitlines()
    return [line.split("\t")[0] for line in lines if line and not line.startswith("#")]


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


def self_test():
    """One change per rule: a break adds that finding alone, a repair of the
    footnote removes that advisory alone."""
    changes = [
        ("paint-no-path", append("S"), 1),
        ("figure-bbox", drop_layout("/BBox"), 1),
        ("placement", drop_layout("/Placement"), 1),
        ("no-outline", drop_outline, 1),
        ("marked-content", append("EMC"), 1),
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
