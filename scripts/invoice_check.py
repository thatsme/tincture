"""Checks what Mustang and veraPDF accept in an electronic invoice and a
receiver should not.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/invoice_check.py              check the invoices
    checks scripts/invoice_check.py --self-test  prove each rule can fail

Mustang 2.27.0 and veraPDF 1.30.2 both pass a file with any of these faults:

1. level: the metadata names another profile than the XML does. Mustang
   checks only that it names one (Factur-X rule BR-HYBRID-15).
2. relationship: the invoice's /AFRelationship is not the one its profile
   asks for (BR-HYBRID-11).
3. page: the page does not show what the XML says: its number, seller, buyer,
   total and bank account (BR-HYBRID-17). Checked on the example, whose page
   is a whole invoice.

The invoices are examples/output/facturx.pdf and the one for each other
profile that scripts/facturx_check.exs builds, so that script runs first.
Files are read with pikepdf and PDFium, and share no code with the library.
"""

import io
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

import pikepdf
import pypdfium2

EXAMPLE = "examples/output/facturx.pdf"
PROFILES = pathlib.Path("tmp/facturx_check/profiles")

# Guideline identifier: level, relationship. From the Factur-X 1.10
# specification, written out here rather than read from the library.
CEN = "urn:cen.eu:en16931:2017"
EXPECTED = {
    "urn:factur-x.eu:1p0:minimum": ("MINIMUM", "/Data"),
    "urn:factur-x.eu:1p0:basicwl": ("BASIC WL", "/Data"),
    CEN + "#compliant#urn:factur-x.eu:1p0:basic": ("BASIC", "/Alternative"),
    CEN: ("EN 16931", "/Alternative"),
    CEN + "#conformant#urn:factur-x.eu:1p0:extended": ("EXTENDED", "/Alternative"),
    CEN + "#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0": ("XRECHNUNG", "/Alternative"),
}

RAM = "{urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100}"
RSM = "{urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100}"


def text_of(root, *path):
    found = root.find(".//" + "/".join(path))
    if found is None or not (found.text or "").strip():
        raise SystemExit(f"FAIL  the invoice XML has no {'/'.join(path)}")
    return found.text.strip()


def squeezed(text):
    return re.sub(r"\s+", "", text)


def findings(pdf_bytes, whole_page):
    """The rules the invoice breaks, each as (rule, explanation)."""
    pdf = pikepdf.open(io.BytesIO(pdf_bytes))
    names = [n for n in pdf.attachments if n in ("factur-x.xml", "xrechnung.xml")]
    if len(names) != 1:
        return [("attachment", f"one invoice expected, found {names}")]

    specification = pdf.attachments[names[0]]
    root = ET.fromstring(specification.get_file().read_bytes())
    guideline = text_of(root, RAM + "GuidelineSpecifiedDocumentContextParameter", RAM + "ID")
    level, relationship = EXPECTED[guideline]
    found = []

    xmp = pdf.Root.Metadata.read_bytes().decode("utf-8")
    declared = re.findall(r"<fx:ConformanceLevel>([^<]*)<", xmp)
    if declared != [level]:
        found.append(("level", f"the XML is {level}, the metadata says {declared}"))

    actual = str(specification.obj.get("/AFRelationship"))
    if actual != relationship:
        found.append(("relationship", f"{level} asks for {relationship}, found {actual}"))

    if whole_page:
        page = squeezed(
            "".join(
                p.get_textpage().get_text_range() for p in pypdfium2.PdfDocument(pdf_bytes)
            )
        )
        shown = {
            "number": text_of(root, RSM + "ExchangedDocument", RAM + "ID"),
            "seller": text_of(root, RAM + "SellerTradeParty", RAM + "Name"),
            "buyer": text_of(root, RAM + "BuyerTradeParty", RAM + "Name"),
            "total": text_of(root, RAM + "GrandTotalAmount"),
            "account": text_of(root, RAM + "IBANID"),
        }
        for what, value in shown.items():
            if squeezed(value) not in page:
                found.append(("page", f"the XML's {what}, {value}, is not on the page"))

    return found


def check():
    built = sorted(PROFILES.glob("*.pdf"))
    if len(built) != len(EXPECTED) - 1:
        print(f"FAIL  {len(built)} invoices in {PROFILES}: run scripts/facturx_check.exs first")
        return False

    passed = True
    for path in [EXAMPLE, *map(str, built)]:
        found = findings(pathlib.Path(path).read_bytes(), whole_page=path == EXAMPLE)
        print(f"{'FAIL' if found else 'PASS'}  {path}")
        for rule, explanation in found:
            print(f"      {rule}: {explanation}")
        passed = passed and not found
    return passed


def damaged(change):
    pdf = pikepdf.open(EXAMPLE)
    change(pdf)
    out = io.BytesIO()
    pdf.save(out)
    return out.getvalue()


def self_test():
    def level(pdf):
        xmp = pdf.Root.Metadata.read_bytes()
        assert xmp.count(b">EN 16931</fx:") == 1
        pdf.Root.Metadata.write(xmp.replace(b">EN 16931</fx:", b">EXTENDED</fx:"))

    def relationship(pdf):
        pdf.attachments["factur-x.xml"].obj["/AFRelationship"] = pikepdf.Name("/Supplement")

    def total(pdf):
        stream = pdf.attachments["factur-x.xml"].obj["/EF"]["/F"]
        xml = stream.read_bytes()
        assert xml.count(b"<ram:GrandTotalAmount>2023.00<") == 1
        stream.write(xml.replace(b"<ram:GrandTotalAmount>2023.00<", b"<ram:GrandTotalAmount>9999.99<"))

    cases = [
        ("undamaged", lambda pdf: None, []),
        ("another profile in the metadata", level, ["level"]),
        ("another relationship", relationship, ["relationship"]),
        ("another total in the XML", total, ["page"]),
    ]
    passed = True
    for name, change, expected in cases:
        rules = [rule for rule, _ in findings(damaged(change), whole_page=True)]
        ok = rules == expected
        print(f"{'PASS' if ok else 'FAIL'}  self-test, {name}: {rules or 'nothing found'}")
        passed = passed and ok
    return passed


if __name__ == "__main__":
    if sys.argv[1:] not in ([], ["--self-test"]):
        raise SystemExit(__doc__)
    sys.exit(0 if (self_test() if sys.argv[1:] else check()) else 1)
