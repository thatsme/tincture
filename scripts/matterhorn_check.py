"""Proves, for every testable condition of the Matterhorn Protocol 1.1, that a
file with that fault is noticed.

The protocol is the PDF Association's list of the 136 ways to fail PDF/UA-1.
scripts/matterhorn.tsv says which check notices each one. This makes the
faulty files, from the examples, and holds every check to that table. It takes
two containers, so scripts/matterhorn_check.sh runs the steps:

    checks scripts/matterhorn_check.py --build   write the files
    verapdf --flavour ua1 ...                    read them with veraPDF
    checks scripts/matterhorn_check.py --verify  compare with the table

--verify also holds the README to these counts, and to the list of veraPDF's
rules that had nothing to check in the undamaged examples.
"""

import io
import re
import struct
import sys
from collections import Counter
from pathlib import Path

import pikepdf
from pikepdf import Array, Dictionary, Name, Operator, String

# The container runs Python isolated, without the script's own directory.
sys.path.insert(0, "scripts")
from reading_check import reading  # noqa: E402
from ua_check import (as_list, check_structure, counts, is_element,  # noqa: E402
                      structure)

TABLE = Path("scripts/matterhorn.tsv")
WORK = Path("tmp/matterhorn")
EXAMPLES = "examples/output/"
COMPLIANT, ACCESSIBLE = "compliant", "accessible"
FORM, INVOICE = "tagged_form", "facturx"
APPENDIX = "linked/Attached documents/Appendix-A"

FAULTS = []


def fault(condition, base=COMPLIANT, on_bytes=None):
    """Registers a function that puts `condition` into a copy of `base`."""
    def register(change):
        FAULTS.append((condition, base, change, on_bytes))
        return change
    return register


# Tools for the faults -------------------------------------------------------

def first(pdf, kind, index=0):
    return [element for found, element, _parent in structure(pdf) if found == kind][index]


def add_element(pdf, kind, parent, **entries):
    element = pdf.make_indirect(Dictionary(Type=Name.StructElem, S=Name(f"/{kind}"), P=parent,
                                           K=Array(), **entries))
    parent.K = Array([*as_list(parent.get("/K")), element])
    return element


def remove(element):
    parent = element.P
    parent.K = Array([kid for kid in as_list(parent.K)
                      if not (is_element(kid) and kid.objgen == element.objgen)])


def swap(array, one, other):
    items = list(array)
    items[one], items[other] = items[other], items[one]
    return Array(items)


def operators(pdf):
    return list(pikepdf.parse_content_stream(pdf.pages[0]))


def set_operators(pdf, items):
    pdf.pages[0].Contents = pdf.make_stream(pikepdf.unparse_content_stream(items))


def draw(pdf, content):
    before = pdf.pages[0].Contents.read_bytes()
    pdf.pages[0].Contents = pdf.make_stream(before + b"\n" + content)


def first_mark(items):
    start = next(i for i, item in enumerate(items) if str(item.operator) == "BDC")
    end = next(i for i in range(start, len(items)) if str(items[i].operator) == "EMC")
    return start, end


def font(pdf, subtype):
    return next(item for item in pdf.objects
                if isinstance(item, Dictionary) and item.get("/Subtype") == subtype)


def composite(pdf):
    return font(pdf, "/Type0")


def descendant(pdf):
    return composite(pdf).DescendantFonts[0]


def annotate(pdf, subtype, tag=None, **entries):
    page = pdf.pages[0]
    annotation = pdf.make_indirect(Dictionary(
        Type=Name.Annot, Subtype=Name(f"/{subtype}"), Rect=Array([100, 100, 120, 120]), F=4,
        **entries))
    if "/Annots" not in page:
        page.Annots = Array()
    page.Annots.append(annotation)
    page.Tabs = Name.S
    if tag:
        root = pdf.Root.StructTreeRoot
        element = add_element(pdf, tag, first(pdf, "Document"), Pg=page.obj,
                              A=Dictionary(O=Name.Layout, Placement=Name.Block))
        element.K = Dictionary(Type=Name.OBJR, Obj=annotation)
        annotation.StructParent = 900
        root.ParentTree.Nums.extend([900, element])
        root.ParentTreeNextKey = 901
    return annotation


def form_xobject(pdf, content, **entries):
    form = pdf.make_stream(content, Type=Name.XObject, Subtype=Name.Form,
                           BBox=Array([0, 0, 20, 20]), **entries)
    resources = pdf.pages[0].Resources
    if "/XObject" not in resources:
        resources.XObject = Dictionary()
    resources.XObject.Fault = form
    return form


def script(pdf, code):
    pdf.Root.OpenAction = Dictionary(S=Name.JavaScript, JS=String(code))


# 01, 02: tagged content, role mapping ----------------------------------------

@fault("01-001", APPENDIX)
def _(pdf):
    """The running header, tagged as a paragraph."""
    items = operators(pdf)
    start = next(i for i, item in enumerate(items) if str(item.operator) == "BDC"
                 and item.operands[0] == "/Artifact")
    page = pdf.pages[0].obj
    entries = next(entry for key, entry in zip(*[iter(pdf.Root.StructTreeRoot.ParentTree.Nums)] * 2)
                   if int(key) == int(page.StructParents))
    mcid = len(entries)
    items[start] = ([Name.P, Dictionary(MCID=mcid)], Operator("BDC"))
    set_operators(pdf, items)
    element = add_element(pdf, "P", first(pdf, "Document"), Pg=page)
    element.K = Array([mcid])
    entries.append(element)


@fault("01-002")
def _(pdf):
    """The first paragraph, marked as decoration."""
    items = operators(pdf)
    start = next(i for i, item in enumerate(items) if str(item.operator) == "BDC"
                 and item.operands[0] == "/P")
    items[start] = ([Name.Artifact], Operator("BMC"))
    set_operators(pdf, items)
    remove(first(pdf, "P"))


@fault("01-003")
def _(pdf):
    items = operators(pdf)
    start, end = first_mark(items)
    items[end:end] = [([], Operator("EMC"))]
    items[start + 1:start + 1] = [([Name.Artifact], Operator("BMC"))]
    set_operators(pdf, items)


@fault("01-004")
def _(pdf):
    items = operators(pdf)
    start, end = first_mark(items)
    items[end:end] = [([], Operator("EMC"))]
    items[start:start] = [([Name.Artifact], Operator("BMC"))]
    set_operators(pdf, items)


@fault("01-005")
def _(pdf):
    draw(pdf, b"0 0 10 10 re f")


@fault("01-006")
def _(pdf):
    first(pdf, "TH").A.Scope = Name.Row


@fault("02-001")
def _(pdf):
    first(pdf, "P").S = Name.Foo


@fault("02-002")
def _(pdf):
    """A heading by another name, mapped to a paragraph."""
    first(pdf, "H2").S = Name.Heading
    pdf.Root.StructTreeRoot.RoleMap = Dictionary(Heading=Name.P)


@fault("02-003")
def _(pdf):
    first(pdf, "P").S = Name.Foo
    pdf.Root.StructTreeRoot.RoleMap = Dictionary(Foo=Name.Bar, Bar=Name.Foo)


@fault("02-004")
def _(pdf):
    pdf.Root.StructTreeRoot.RoleMap = Dictionary(P=Name.Span)


# 03 to 08: flicker, colour, sound, metadata, dictionary, OCR -----------------

@fault("03-001")
def _(pdf):
    annotation = annotate(pdf, "Link", Contents=String("x"))
    annotation.A = Dictionary(S=Name.Hide, T=String("x"))


@fault("03-002")
def _(pdf):
    annotate(pdf, "Movie", "Annot", Contents=String("x"))


@fault("03-003")
def _(pdf):
    script(pdf, "app.setInterval('flash()', 50)")


@fault("04-001")
def _(pdf):
    """A heading only its size and colour give away."""
    first(pdf, "H2").S = Name.P


@fault("05-001")
def _(pdf):
    annotate(pdf, "Screen", "Annot", Contents=String("x"))


@fault("05-002")
def _(pdf):
    annotate(pdf, "Sound", "Annot", Contents=String("x"))


@fault("05-003")
def _(pdf):
    script(pdf, "app.beep()")


def drop_metadata(pattern):
    def change(pdf):
        before = pdf.Root.Metadata.read_bytes()
        after = re.sub(pattern, b"", before, flags=re.S)
        assert after != before
        pdf.Root.Metadata.write(after)
    return change


@fault("06-001")
def _(pdf):
    del pdf.Root["/Metadata"]


fault("06-002")(drop_metadata(rb"<pdfuaid:part>.*?</pdfuaid:part>"))
fault("06-003")(drop_metadata(rb"<dc:title>.*?</dc:title>"))


@fault("06-004")
def _(pdf):
    xmp = pdf.Root.Metadata.read_bytes()
    assert xmp.count(b">Accessible document template<") == 1
    pdf.Root.Metadata.write(xmp.replace(b">Accessible document template<", b">Untitled 1<"))


@fault("07-001")
def _(pdf):
    del pdf.Root.ViewerPreferences["/DisplayDocTitle"]


@fault("07-002")
def _(pdf):
    pdf.Root.ViewerPreferences.DisplayDocTitle = False


@fault("08-001")
@fault("08-002")
def _(pdf):
    """Invisible text, which is how recognised text lies over a scan."""
    draw(pdf, b"/Artifact BMC BT 3 Tr /F1 9 Tf 50 50 Td <00410041> Tj ET EMC")


@fault("08-003")
def _(pdf):
    pdf.Root.MarkInfo.Suspects = True


# 09 to 11: appropriate tags, characters, language -----------------------------

@fault("09-001")
@fault("study-1")
def _(pdf):
    """Two sections in the wrong order."""
    document = first(pdf, "Document")
    document.K = swap(document.K, 2, 3)


@fault("09-002")
def _(pdf):
    """A table inside a heading."""
    table = first(pdf, "Table")
    remove(table)
    heading = first(pdf, "H2")
    heading.K = Array([*as_list(heading.K), table])
    table.P = heading


@fault("09-003")
def _(pdf):
    first(pdf, "P").S = Name.BlockQuote


@fault("09-004")
def _(pdf):
    add_element(pdf, "P", first(pdf, "Table"))


@fault("09-004")
def _(pdf):
    first(pdf, "TR").S = Name.Div


@fault("09-005")
def _(pdf):
    first(pdf, "LI").S = Name.P


@fault("09-005")
def _(pdf):
    first(pdf, "LBody").S = Name.P


@fault("09-006")
def _(pdf):
    add_element(pdf, "P", add_element(pdf, "TOC", first(pdf, "Document")))


@fault("09-006")
def _(pdf):
    first(pdf, "P").S = Name.TOCI


@fault("09-007")
def _(pdf):
    add_element(pdf, "P", add_element(pdf, "Ruby", first(pdf, "P")))


@fault("09-007")
def _(pdf):
    add_element(pdf, "RB", first(pdf, "P"))


@fault("09-008")
def _(pdf):
    add_element(pdf, "P", add_element(pdf, "Warichu", first(pdf, "P")))


@fault("09-008")
def _(pdf):
    add_element(pdf, "WT", first(pdf, "P"))


@fault("10-001")
@fault("31-027")
def _(pdf):
    del composite(pdf)["/ToUnicode"]


@fault("11-001")
@fault("11-002")
@fault("11-003")
@fault("11-004")
@fault("11-005", FORM)
def _(pdf):
    del pdf.Root["/Lang"]


@fault("11-006")
def _(pdf):
    del pdf.Root["/Lang"]
    xmp = pdf.Root.Metadata.read_bytes()
    pdf.Root.Metadata.write(xmp.replace(b'xml:lang="en-GB"', b'xml:lang="x-default"'))


@fault("11-007")
def _(pdf):
    pdf.Root.Lang = String("de-DE")


# 12 to 19: stretched characters, graphics, headings, tables, lists, formulas,
# headers and footers, notes ---------------------------------------------------

@fault("12-001")
def _(pdf):
    """Text that is drawn as one thing and read as another."""
    first(pdf, "P").ActualText = String("(")


@fault("13-001")
def _(pdf):
    first(pdf, "Figure").S = Name.P


@fault("13-002")
def _(pdf):
    pdf.pages[0].Annots[0].Contents = String("link")


@fault("13-003")
def _(pdf):
    first(pdf, "Caption").S = Name.P


@fault("13-004")
def _(pdf):
    del first(pdf, "Figure")["/Alt"]


@fault("13-005")
def _(pdf):
    figure = first(pdf, "Figure")
    figure.ActualText = figure.Alt
    del figure["/Alt"]


@fault("13-006")
def _(pdf):
    """One picture, tagged as two."""
    figure = first(pdf, "Figure")
    add_element(pdf, "Figure", figure.P, Alt=String("A bar."), A=figure.A)


@fault("13-007")
def _(pdf):
    """A table given as a picture of one."""
    table = first(pdf, "Table")
    table.S = Name.Figure
    table.Alt = String("A table.")
    table.K = Array()


@fault("14-001")
def _(pdf):
    first(pdf, "H1").S = Name.P


@fault("14-002")
@fault("study-3")
def _(pdf):
    first(pdf, "H1").S = Name.H2


@fault("14-003")
@fault("study-3")
def _(pdf):
    first(pdf, "H2", 1).S = Name.H4


@fault("14-004")
def _(pdf):
    first(pdf, "H2").S = Name.HII


@fault("14-005")
def _(pdf):
    add_element(pdf, "P", first(pdf, "Sect"), ActualText=String("1.1.1.1.1.1.1 Scope"))


@fault("14-006")
def _(pdf):
    for kind, element, _parent in structure(pdf):
        if kind in ("H1", "H2"):
            element.S = Name.H
    add_element(pdf, "H", first(pdf, "Sect"))


@fault("14-007")
def _(pdf):
    first(pdf, "H2").S = Name.H


@fault("15-001")
def _(pdf):
    first(pdf, "TH", 0).S = Name.TD


@fault("15-002")
def _(pdf):
    first(pdf, "TH", 1).S = Name.TD


@fault("15-003")
def _(pdf):
    del first(pdf, "TH")["/A"]


@fault("15-004")
def _(pdf):
    """A list given as a table."""
    items = first(pdf, "L")
    items.S = Name.Table
    for kind, element, _parent in structure(pdf):
        if kind == "LI":
            element.S = Name.TR
        elif kind in ("Lbl", "LBody"):
            element.S = Name.TD


@fault("15-005")
def _(pdf):
    first(pdf, "TH", 1).A.Scope = Name.Both


@fault("16-001")
def _(pdf):
    first(pdf, "Lbl").ActualText = String("1.")


@fault("16-002")
def _(pdf):
    first(pdf, "L").A = Dictionary(O=Name.List, ListNumbering=Name.Disc)


@fault("16-003")
def _(pdf):
    for kind, element, _parent in structure(pdf):
        if kind in ("L", "LI", "Lbl", "LBody"):
            element.S = Name.Span if kind in ("Lbl", "LBody") else Name.P


@fault("17-001")
def _(pdf):
    first(pdf, "TD", 1).ActualText = String("a = b")


@fault("17-002")
def _(pdf):
    figure = first(pdf, "Figure")
    figure.S = Name.Formula
    del figure["/Alt"]


@fault("17-003")
def _(pdf):
    paragraph = first(pdf, "P")
    paragraph.S = Name.Formula
    paragraph.Alt = String("x")
    for item in pdf.objects:
        if isinstance(item, Dictionary) and item.get("/Subtype") == "/Type0":
            del item["/ToUnicode"]


def header_kind(properties):
    def change(pdf):
        items = operators(pdf)
        start = next(i for i, item in enumerate(items) if str(item.operator) == "BDC"
                     and item.operands[0] == "/Artifact")
        items[start] = ([Name.Artifact, properties], Operator("BDC"))
        set_operators(pdf, items)
    return change


fault("18-001", APPENDIX)(header_kind(Dictionary()))
fault("18-002", APPENDIX)(header_kind(Dictionary(Type=Name.Pagination)))


@fault("19-001")
def _(pdf):
    first(pdf, "Note").S = Name.P


@fault("19-002")
def _(pdf):
    """A reference to the note, given as plain text."""
    add_element(pdf, "Span", first(pdf, "P"), ActualText=String("see the note"))


@fault("19-003")
def _(pdf):
    del first(pdf, "Note")["/ID"]


@fault("19-004")
def _(pdf):
    add_element(pdf, "Note", first(pdf, "Sect"), ID=first(pdf, "Note").ID)


# 20 to 26: optional content, files, threads, forms, XFA, encryption -----------

@fault("20-001")
def _(pdf):
    pdf.Root.OCProperties = Dictionary(OCGs=Array(), D=Dictionary(Name=String("a")),
                                       Configs=Array([Dictionary(Name=String(""))]))


@fault("20-002")
def _(pdf):
    pdf.Root.OCProperties = Dictionary(OCGs=Array(), D=Dictionary())


@fault("20-003")
def _(pdf):
    pdf.Root.OCProperties = Dictionary(OCGs=Array(), D=Dictionary(Name=String("a"), AS=Array()))


@fault("21-001", INVOICE)
def _(pdf):
    del pdf.attachments["factur-x.xml"].obj["/UF"]


@fault("21-001", INVOICE)
def _(pdf):
    del pdf.attachments["factur-x.xml"].obj["/F"]


@fault("22-001")
def _(pdf):
    pdf.Root.Threads = Array([pdf.make_indirect(Dictionary(Type=Name.Thread))])


@fault("24-001", FORM)
def _(pdf):
    """A field drawn on the page and not made one."""
    form = first(pdf, "Form")
    form.K = Array()


@fault("25-001", FORM)
def _(pdf):
    pdf.Root.AcroForm.XFA = pdf.make_stream(
        b'<xdp:xdp xmlns:xdp="http://ns.adobe.com/xdp/">'
        b'<config xmlns="http://www.xfa.org/schema/xci/3.0/"><acrobat><acrobat7>'
        b"<dynamicRender>required</dynamicRender></acrobat7></acrobat></config></xdp:xdp>")


def no_permissions(data):
    changed = re.sub(rb"/P (-\d+)", rb"/Q \1", data)
    assert changed != data
    return changed


def no_accessibility(data):
    """Clears the tenth bit, extraction for accessibility."""
    changed = re.sub(rb"/P (-\d+)",
                     lambda found: (b"/P %d" % (int(found[1]) & ~512)).ljust(len(found[0])), data)
    assert changed != data
    return changed


fault("26-001", on_bytes=no_permissions)(lambda pdf: None)
fault("26-002", on_bytes=no_accessibility)(lambda pdf: None)


# 28 to 30: annotations, actions, XObjects --------------------------------------

@fault("28-001", FORM)
def _(pdf):
    """Two fields in the wrong order."""
    section = first(pdf, "Sect")
    section.K = swap(section.K, 1, 2)


@fault("28-002")
def _(pdf):
    annotate(pdf, "Highlight", Contents=String("x"),
             QuadPoints=Array([100, 120, 120, 120, 100, 100, 120, 100]))


@fault("28-003", FORM)
def _(pdf):
    """A field that is there for its looks."""
    pdf.pages[0].Annots[0].TU = String("decorative box")


@fault("28-004")
def _(pdf):
    annotate(pdf, "Highlight", "Annot",
             QuadPoints=Array([100, 120, 120, 120, 100, 100, 120, 100]))


@fault("28-005", FORM)
def _(pdf):
    del pdf.pages[0].Annots[0]["/TU"]


@fault("28-006")
def _(pdf):
    annotate(pdf, "Foo")


@fault("28-007")
def _(pdf):
    annotate(pdf, "TrapNet", Contents=String("x"))


@fault("28-008")
def _(pdf):
    del pdf.pages[0]["/Tabs"]


@fault("28-009")
def _(pdf):
    pdf.pages[0].Tabs = Name.R


@fault("28-010", FORM)
def _(pdf):
    first(pdf, "Form").S = Name.Div


@fault("28-011")
def _(pdf):
    first(pdf, "Link").S = Name.Span


@fault("28-012")
def _(pdf):
    del pdf.pages[0].Annots[0]["/Contents"]


@fault("28-013")
def _(pdf):
    pdf.pages[0].Annots[0].A.IsMap = True


def media_clip(**entries):
    def change(pdf):
        clip = Dictionary(Type=Name.MediaClip, S=Name.MCD,
                          D=Dictionary(Type=Name.Filespec, F=String("a.mp4"), UF=String("a.mp4")),
                          **entries)
        rendition = Dictionary(Type=Name.Rendition, S=Name.MR, C=clip)
        annotate(pdf, "Screen", "Annot", Contents=String("x"), P=pdf.pages[0].obj,
                 A=Dictionary(S=Name.Rendition, OP=0, R=rendition))
    return change


fault("28-014")(media_clip(Alt=Array([String(""), String("x")])))
fault("28-015")(media_clip(CT=String("video/mp4")))


@fault("28-016")
def _(pdf):
    embedded = pdf.make_stream(b"x", Type=Name.EmbeddedFile)
    annotate(pdf, "FileAttachment", "Annot", Contents=String("x"),
             FS=Dictionary(Type=Name.Filespec, F=String("a"), EF=Dictionary(F=embedded)))


@fault("28-017")
def _(pdf):
    annotate(pdf, "PrinterMark", "Annot", Contents=String("x"))


@fault("28-018")
def _(pdf):
    annotate(pdf, "PrinterMark", AP=Dictionary(N=form_xobject(pdf, b"0 0 5 5 re f")))


@fault("29-001")
def _(pdf):
    script(pdf, "app.setTimeOut('giveUp()', 1000)")


@fault("30-001")
def _(pdf):
    form_xobject(pdf, b"", Ref=Dictionary(F=String("a.pdf"), Page=0))
    draw(pdf, b"/Artifact BMC /Fault Do EMC")


@fault("30-002")
def _(pdf):
    page = pdf.pages[0].obj
    form_xobject(pdf, b"/P <</MCID 0>> BDC 0 0 5 5 re f EMC", StructParents=901)
    element = add_element(pdf, "P", first(pdf, "Document"), Pg=page)
    element.K = Dictionary(Type=Name.MCR, Stm=pdf.pages[0].Resources.XObject.Fault, MCID=0, Pg=page)
    pdf.Root.StructTreeRoot.ParentTree.Nums.extend([901, Array([element])])
    draw(pdf, b"/Fault Do q 1 0 0 1 30 0 cm /Fault Do Q")


# 31: fonts ---------------------------------------------------------------------

def own_cmap(registry="Adobe", ordering="Identity", supplement=0, declared_mode=0, use=None):
    def change(pdf):
        cmap = pdf.make_stream(
            f"/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CIDSystemInfo 3 dict "
            f"dup begin /Registry ({registry}) def /Ordering ({ordering}) def /Supplement "
            f"{supplement} def end def /CMapName /Fault def /CMapType 1 def /WMode 0 def "
            f"1 begincodespacerange <0000> <ffff> endcodespacerange "
            f"1 begincidrange <0000> <ffff> 0 endcidrange endcmap end end".encode(),
            Type=Name.CMap, CMapName=Name.Fault, WMode=declared_mode,
            CIDSystemInfo=Dictionary(Registry=String(registry), Ordering=String(ordering),
                                     Supplement=supplement))
        if use:
            cmap.UseCMap = Name(f"/{use}")
        composite(pdf).Encoding = cmap
        descendant(pdf).CIDSystemInfo = Dictionary(
            Registry=String("Adobe"), Ordering=String("Identity"), Supplement=0)
    return change


fault("31-001")(own_cmap(registry="Fault"))
fault("31-002")(own_cmap(ordering="Fault"))
fault("31-003")(own_cmap(supplement=3))
fault("31-007")(own_cmap(declared_mode=1))
fault("31-008")(own_cmap(use="Fault"))


@fault("31-004")
def _(pdf):
    descendant(pdf).CIDToGIDMap = Name.Fault


@fault("31-005")
def _(pdf):
    del descendant(pdf)["/CIDToGIDMap"]


@fault("31-006")
def _(pdf):
    composite(pdf).Encoding = Name.Fault


@fault("31-009")
def _(pdf):
    del descendant(pdf).FontDescriptor["/FontFile2"]


@fault("31-010")
def _(pdf):
    """Restricted-licence embedding, in the OS/2 table's fsType."""
    def restrict(program, _entry, offset):
        program[offset + 8:offset + 10] = struct.pack(">H", 2)
    edit_table(descendant(pdf).FontDescriptor, pdf, b"OS/2", restrict)


@fault("31-011")
def _(pdf):
    """The letter e, sent to a glyph the font does not have."""
    glyphs = bytearray(descendant(pdf).CIDToGIDMap.read_bytes())
    glyphs[2 * ord("e"):2 * ord("e") + 2] = struct.pack(">H", 60000)
    descendant(pdf).CIDToGIDMap = pdf.make_stream(bytes(glyphs))


def type1(pdf, names):
    program = pdf.make_stream(b"%!PS-AdobeFont-1.0: Fault\n", Length1=26, Length2=0, Length3=0)
    descriptor = Dictionary(Type=Name.FontDescriptor, FontName=Name.Fault, Flags=32,
                            FontBBox=Array([0, 0, 1, 1]), ItalicAngle=0, Ascent=1, Descent=0,
                            CapHeight=1, StemV=1, FontFile=program, CharSet=String(names))
    pdf.pages[0].Resources.Font.Fault = pdf.make_indirect(Dictionary(
        Type=Name.Font, Subtype=Name.Type1, BaseFont=Name.Fault, FirstChar=65, LastChar=65,
        Widths=Array([500]), Encoding=Name.WinAnsiEncoding, FontDescriptor=descriptor))


fault("31-012")(lambda pdf: type1(pdf, "/A"))
fault("31-013")(lambda pdf: type1(pdf, "/A/B/C"))


def cid_set(content):
    def change(pdf):
        descendant(pdf).FontDescriptor.CIDSet = pdf.make_stream(content)
    return change


fault("31-014")(cid_set(b"\x80"))
fault("31-015")(cid_set(b"\xff" * 8192))


@fault("31-016")
def _(pdf):
    descendant(pdf).W = Array([0, 65535, 777])


def edit_table(descriptor, pdf, wanted, change):
    program = bytearray(descriptor.FontFile2.read_bytes())
    for index in range(struct.unpack(">H", program[4:6])[0]):
        entry = 12 + 16 * index
        if program[entry:entry + 4] == wanted:
            change(program, entry, struct.unpack(">I", program[entry + 8:entry + 12])[0])
    descriptor.FontFile2 = pdf.make_stream(bytes(program), Length1=len(program))


def all_cmaps(platform, encoding):
    def change(program, _entry, offset):
        for index in range(struct.unpack(">H", program[offset + 2:offset + 4])[0]):
            place = offset + 4 + 8 * index
            program[place:place + 4] = struct.pack(">HH", platform, encoding)
    return change


def truetype(pdf):
    return font(pdf, "/TrueType")


def edit_cmap(pdf, change):
    edit_table(truetype(pdf).FontDescriptor, pdf, b"cmap", change)


@fault("31-017", ACCESSIBLE)
def _(pdf):
    edit_cmap(pdf, all_cmaps(3, 0))


@fault("31-018", ACCESSIBLE)
def _(pdf):
    """Every character renamed to one the font has no glyph for."""
    truetype(pdf).Encoding = Dictionary(
        BaseEncoding=Name.WinAnsiEncoding, Differences=Array([33] + [Name.aihiragana] * 90))


@fault("31-019", ACCESSIBLE)
def _(pdf):
    del truetype(pdf)["/Encoding"]


@fault("31-020", ACCESSIBLE)
def _(pdf):
    truetype(pdf).Encoding = Dictionary(Type=Name.Encoding)


@fault("31-021", ACCESSIBLE)
def _(pdf):
    truetype(pdf).Encoding = Name.MacExpertEncoding


@fault("31-022", ACCESSIBLE)
def _(pdf):
    truetype(pdf).Encoding = Dictionary(
        BaseEncoding=Name.WinAnsiEncoding, Differences=Array([200, Name.notaglyphname]))


@fault("31-023", ACCESSIBLE)
def _(pdf):
    truetype(pdf).Encoding = Dictionary(
        BaseEncoding=Name.WinAnsiEncoding, Differences=Array([200, Name.Eacute]))
    edit_cmap(pdf, all_cmaps(1, 0))


@fault("31-024", ACCESSIBLE)
def _(pdf):
    truetype(pdf).FontDescriptor.Flags = 4


@fault("31-025", ACCESSIBLE)
def _(pdf):
    def rename(program, entry, _offset):
        program[entry:entry + 4] = b"cmaq"
    truetype(pdf).FontDescriptor.Flags = 4
    del truetype(pdf)["/Encoding"]
    edit_cmap(pdf, rename)


@fault("31-026", ACCESSIBLE)
def _(pdf):
    truetype(pdf).FontDescriptor.Flags = 4
    del truetype(pdf)["/Encoding"]


def map_e_to(target):
    """Rewrites a font's ToUnicode so that only the letter e is wrong."""
    def change(pdf):
        lines = [b"%d beginbfrange" % 3, b"<0020> <0064> <0020>", b"<0066> <00FF> <0066>",
                 b"<2010> <203A> <2010>", b"endbfrange", b"1 beginbfchar",
                 b"<0065> <" + target + b">", b"endbfchar"]
        cmap = composite(pdf).ToUnicode.read_bytes()
        cmap = re.sub(rb"(?s)\d+ begin(bfchar|bfrange).*?end\1\s*", b"", cmap)
        place = cmap.index(b"endcodespacerange") + len(b"endcodespacerange")
        composite(pdf).ToUnicode = pdf.make_stream(
            cmap[:place] + b"\n" + b"\n".join(lines) + cmap[place:])
    return change


fault("31-028")(map_e_to(b"0000"))
fault("31-029")(map_e_to(b"FEFF"))


@fault("31-030")
def _(pdf):
    draw(pdf, b"/Artifact BMC BT /F1 9 Tf 50 50 Td <0000> Tj ET EMC")


# The five kinds of damage in "PDFa11yMut" (arXiv 2611.21628), whose files the
# author gave to PAC, Acrobat and veraPDF. 1 and 3 are above.

@fault("study-2")
def _(pdf):
    """A list item missing from the tags."""
    remove(first(pdf, "LI", 1))


@fault("study-4")
def _(pdf):
    """Two list items, each tagged with the other's text."""
    one, other = first(pdf, "LBody", 0), first(pdf, "LBody", 1)
    one.K, other.K = other.K, one.K


@fault("study-5")
def _(pdf):
    """A row's cells, read from right to left."""
    row = first(pdf, "TR", 1)
    row.K = Array(reversed(list(row.K)))


STUDY = {"study-1": "record", "study-2": "record", "study-3": "verapdf 7.4.2-1",
         "study-4": "record", "study-5": "record"}


# Running it ----------------------------------------------------------------------

def table():
    rows = [line.split("\t") for line in TABLE.read_text(encoding="utf-8").splitlines()
            if line and not line.startswith("#")]
    return {condition: (kind, check) for condition, kind, check in rows}


def names():
    seen = Counter()
    for condition, base, change, on_bytes in FAULTS:
        seen[condition] += 1
        yield f"{condition}-{seen[condition]}", condition, base, change, on_bytes


def build():
    WORK.mkdir(parents=True, exist_ok=True)
    for old in WORK.iterdir():
        old.unlink()
    total = 0
    for name, _condition, base, change, on_bytes in names():
        with pikepdf.open(f"{EXAMPLES}{base}.pdf") as pdf:
            change(pdf)
            out = io.BytesIO()
            encryption = pikepdf.Encryption(owner="", user="", R=6) if on_bytes else None
            pdf.save(out, encryption=encryption)
        data = out.getvalue()
        (WORK / f"{name}.pdf").write_bytes(on_bytes(data) if on_bytes else data)
        total += 1
    for base in sorted({base for _condition, base, _change, _bytes in FAULTS}):
        with pikepdf.open(f"{EXAMPLES}{base}.pdf") as pdf:
            pdf.save(WORK / f"undamaged-{base.split('/')[-1]}.pdf")
    print(f"wrote {total} files with a fault")
    return False


def verapdf_failures():
    """For each file, the rules veraPDF fails, or None where it gives no verdict."""
    report = (WORK / "report.xml").read_text(encoding="utf-8")
    failures = {}
    for job in re.findall(r"<job>.*?</job>", report, re.S):
        name = re.search(r"([^/]+)\.pdf</name>", job)[1]
        failed = {f"{clause}-{test}" for clause, test in re.findall(
            r'clause="([^"]+)" testNumber="(\d+)" status="failed"', job)}
        failures[name] = None if "<taskException" in job else failed
    return failures


def noticed(check, failures, own, changed):
    how, _space, rules = check.partition(" ")
    if how == "record":
        return changed
    if how == "own":
        return own is not None and rules in own
    if rules == "unreadable":
        return failures is None
    return failures is not None and bool(failures & set(rules.split()))


def verify():
    failed = False
    conditions = table()
    failures = verapdf_failures()
    readings, own_before = {}, {}
    tested = Counter()
    reported_by_verapdf = set()

    # The copies are saved by pikepdf. Saving alone must change nothing, or a
    # fault would seem noticed that was not.
    for base in sorted({base for _condition, base, _change, _bytes in FAULTS}):
        name = f"undamaged-{base.split('/')[-1]}"
        before = Path(f"{EXAMPLES}{base}.pdf").read_bytes()
        after = (WORK / f"{name}.pdf").read_bytes()
        same = (failures.get(name) == set() and reading(after) == reading(before)
                and counts(check_structure(io.BytesIO(after))[0])
                == counts(check_structure(io.BytesIO(before))[0]))
        print(f"{'PASS' if same else 'FAIL'}  {name}: no check notices anything")
        failed = failed or not same

    for name, condition, base, _change, _bytes in names():
        check = STUDY.get(condition) or conditions.get(condition, ("", ""))[1]
        if not check:
            print(f"FAIL  {name}: {TABLE} does not list {condition}")
            failed = True
            continue
        if base not in readings:
            data = Path(f"{EXAMPLES}{base}.pdf").read_bytes()
            readings[base] = reading(data)
            own_before[base] = counts(check_structure(io.BytesIO(data))[0])
        own, changed = None, None
        if check.startswith("own"):
            own = counts(check_structure(io.BytesIO((WORK / f"{name}.pdf").read_bytes()))[0])
            own -= own_before[base]
        elif check == "record":
            changed = reading((WORK / f"{name}.pdf").read_bytes()) != readings[base]
        ok = name in failures and noticed(check, failures[name], own, changed)
        tested[condition] += ok
        if failures.get(name) != set():
            reported_by_verapdf.add(condition)
        if not ok:
            found = {"verapdf": failures.get(name, "no report"), "own": own, "record": changed}
            print(f"FAIL  {name}: {check} did not notice it: {found}")
            failed = True

    for condition, (kind, _check) in conditions.items():
        if kind != "none" and not tested[condition]:
            print(f"FAIL  {condition}: no file proves it")
            failed = True

    kinds = Counter(kind for kind, _check in conditions.values())
    if (kinds["machine"], kinds["human"], kinds["none"]) != (87, 47, 2):
        print(f"FAIL  {TABLE} does not list the protocol's conditions: {dict(kinds)}")
        failed = True

    ways = Counter(check.split()[0] for kind, check in conditions.values() if kind != "none")
    print(f"{'FAIL' if failed else 'PASS'}  {len(FAULTS)} files with a fault; of the protocol's "
          f"136 conditions, 2 set no test, and the other 134 are noticed by veraPDF "
          f"({ways['verapdf']}), ua_check.py ({ways['own']}) and the reading records "
          f"({ways['record']})")

    # The table names one check for each condition. Another may report
    # something too, so what veraPDF passes is counted from its report.
    alone = Counter(check.split()[0] for condition, (kind, check) in conditions.items()
                    if kind != "none" and condition not in reported_by_verapdf)
    print(f"      veraPDF passes every file for {alone['own']} of the {ways['own']}, and for "
          f"{alone['record']} of the {ways['record']}")
    readme = " ".join(Path("README.md").read_text(encoding="utf-8").split())
    wanted = [f"an independent validator | {ways['verapdf']} |",
              f"what Tincture never writes | {ways['own']} |",
              f"as a screen reader is given them | {ways['record']} |",
              f"the other {sum(ways.values())} faults",
              f"veraPDF passes the files for {alone['own']} of the {ways['own']}",
              f"and for {alone['record']} of the {ways['record']}"]
    missing = [text for text in wanted if text not in readme]
    print(f"{'FAIL' if missing else 'PASS'}  the README gives these counts"
          f"{': it lacks ' + repr(missing) if missing else ''}")
    failed = failed or bool(missing)
    return exercised() or failed


def exercised():
    """veraPDF's rules that had nothing to check in the examples, against the
    list the README gives."""
    report = (WORK / "examples.xml").read_text(encoding="utf-8")
    checks = Counter()
    for clause, test, passed in re.findall(
            r'clause="([^"]+)" testNumber="(\d+)" status="passed"[^>]*passedChecks="(\d+)"', report):
        checks[f"{clause}-{test}"] += int(passed)
    total = int(re.search(r'passedRules="(\d+)"', report)[1])
    used = sum(1 for count in checks.values() if count)
    readme = " ".join(Path("README.md").read_text(encoding="utf-8").split())
    sentence = f"{used} of the {total} rules had something to check"
    listed = re.search(r"The other (\d+) had nothing to check: (.*?)\.(?: |$)", readme)
    unused = set(re.findall(r"`([\d.]+-\d+)`", listed[2])) if listed else set()
    ok = sentence in readme and len(unused) == total - used and not unused & {
        rule for rule, count in checks.items() if count}
    print(f"{'PASS' if ok else 'FAIL'}  the README says that {sentence}, and lists the others")
    return not ok


if __name__ == "__main__":
    modes = {("--build",): build, ("--verify",): verify}
    mode = modes.get(tuple(sys.argv[1:]))
    if mode is None:
        raise SystemExit(__doc__)
    sys.exit(1 if mode() else 0)
