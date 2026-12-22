"""Reads the files attached to examples/output/attached_files.pdf back, in two
engines that share no code with Tincture.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/attachment_check.py              check the example
    checks scripts/attachment_check.py --self-test  prove the check can fail

veraPDF checks that an attachment's entries are present. It does not say that
a reader gets the right bytes. This follows every connection with pikepdf - the
catalog's name tree and its /AF, then /F and /UF to the stream - and asks
PDFium, the engine in Chrome and Edge, for the list a viewer would show. Each
must give exactly the names and contents expected.

Needs pikepdf and pypdfium2.
"""

import ctypes
import io
import sys

import pikepdf
import pypdfium2.raw as pdfium

EXAMPLE = "examples/output/attached_files.pdf"

EXPECTED = {
    "prices.csv": (
        '"Item","Description","Price EUR"\r\n'
        '"FM-220","Flow meter","1480.00"\r\n'
        '"PT-110","Pressure transmitter","615.00"\r\n'
        '"TC-045","Thermocouple, type K","48.50"\r\n'
    ).encode(),
    "Pr\u00e9avis \u2013 notes.txt": (
        "Prices exclude VAT and delivery.\n"
        "They apply from 1 January 2027 until a new list replaces them.\n"
    ).encode(),
}


def by_pikepdf(data):
    """The attachments found by each route, as {route: {name: contents}}."""
    routes = {}
    with pikepdf.open(io.BytesIO(data)) as pdf:
        tree = pdf.Root.get("/Names", {}).get("/EmbeddedFiles", {}).get("/Names", [])
        listed = [(str(tree[i]), tree[i + 1]) for i in range(0, len(tree), 2)]
        associated = [(str(spec.UF), spec) for spec in pdf.Root.get("/AF", [])]
        for route, specs in (("name tree", listed), ("/AF", associated)):
            for key in ("/F", "/UF"):
                routes[f"{route}, {key}"] = {
                    name: spec.EF[key].read_bytes() for name, spec in specs if key in spec.EF
                }
    return routes


def by_pdfium(data):
    """The attachments PDFium lists, as {name: contents}."""
    document = pdfium.FPDF_LoadMemDocument(data, len(data), None)
    if not document:
        raise ValueError("PDFium cannot open the document")
    found = {}
    try:
        for index in range(pdfium.FPDFDoc_GetAttachmentCount(document)):
            attachment = pdfium.FPDFDoc_GetAttachment(document, index)
            size = pdfium.FPDFAttachment_GetName(attachment, None, 0)
            name = ctypes.create_string_buffer(size)
            pdfium.FPDFAttachment_GetName(
                attachment, ctypes.cast(name, ctypes.POINTER(pdfium.FPDF_WCHAR)), size
            )
            length = ctypes.c_ulong()
            pdfium.FPDFAttachment_GetFile(attachment, None, 0, ctypes.byref(length))
            contents = ctypes.create_string_buffer(length.value)
            pdfium.FPDFAttachment_GetFile(attachment, contents, length.value, ctypes.byref(length))
            found[name.raw.decode("utf-16-le").rstrip("\0")] = contents.raw[: length.value]
    finally:
        pdfium.FPDF_CloseDocument(document)
    return found


def problems(data):
    """What differs from EXPECTED, one line per route."""
    routes = by_pikepdf(data)
    routes["PDFium"] = by_pdfium(data)
    return [
        f"{route}: expected {sorted(EXPECTED)}, found "
        f"{ {name: len(contents) for name, contents in sorted(found.items())} }"
        for route, found in routes.items()
        if found != EXPECTED
    ]


def broken_copies(data):
    """Copies of the example, each with one connection or its data damaged."""

    def damaged(change):
        with pikepdf.open(io.BytesIO(data)) as pdf:
            change(pdf)
            out = io.BytesIO()
            pdf.save(out)
            return out.getvalue()

    def drop_af(pdf):
        del pdf.Root["/AF"]

    def drop_tree(pdf):
        del pdf.Root["/Names"]

    def drop_f(pdf):
        del pdf.Root.AF[0].EF["/F"]

    def swap(pdf):
        first, second = pdf.Root.AF
        first.EF, second.EF = second.EF, first.EF

    def change_byte(pdf):
        stream = pdf.Root.AF[0].EF.F
        stream.write(stream.read_bytes().replace(b"615.00", b"616.00"))

    return {
        "no /AF": damaged(drop_af),
        "no name tree": damaged(drop_tree),
        "no /F in /EF": damaged(drop_f),
        "contents exchanged": damaged(swap),
        "one byte changed": damaged(change_byte),
    }


def main(arguments):
    with open(EXAMPLE, "rb") as file:
        data = file.read()

    pdfium.FPDF_InitLibrary()

    if arguments == ["--self-test"]:
        missed = [name for name, copy in broken_copies(data).items() if not problems(copy)]
        for name in missed:
            print(f"FAIL  self-test: {name} was not caught")
        if not missed:
            print("PASS  self-test: every broken copy is caught")
        return 1 if missed else 0

    if arguments:
        print(__doc__)
        return 2

    found = problems(data)
    for problem in found:
        print(f"FAIL  {EXAMPLE}: {problem}")
    if not found:
        print(f"PASS  {EXAMPLE}: {len(EXPECTED)} attachments, the same in pikepdf and PDFium")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
