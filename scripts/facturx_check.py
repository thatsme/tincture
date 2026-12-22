"""Validates the electronic invoice, examples/output/facturx.pdf, with Mustang.

    python -I scripts/facturx_check.py              check the example
    python -I scripts/facturx_check.py --self-test  prove the check can fail

veraPDF checks the PDF. Mustang checks the hybrid as a whole: that it is
PDF/A-3, that the metadata announces the invoice, and that the XML follows its
profile's schema and the business rules of EN 16931, sums included. It runs in
the container scripts/mustang/Dockerfile describes, with no network.

The self-test breaks the invoice several ways, one at a time, and requires
Mustang to reject every copy.

Needs Docker, and pikepdf for the self-test.
"""

import re
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

IMAGE = "tincture-mustang:2.27.0"
EXAMPLE = Path("examples/output/facturx.pdf")
WORK = Path("tmp/facturx_check")


def build():
    subprocess.run(["docker", "build", "-q", "-t", IMAGE, "scripts/mustang"],
                   check=True, stdout=subprocess.DEVNULL)


def validate(path):
    """Mustang's verdict on a file: (valid, its report)."""
    run = subprocess.run(
        ["docker", "run", "--rm", "--network", "none", "-v",
         f"{path.resolve().parent}:/data:ro", IMAGE, f"/data/{path.name}"],
        capture_output=True, text=True, encoding="utf-8")
    # A verdict each on the PDF, the XML and the file. The file's, and the exit
    # status, follow the XML alone: Mustang 2.27.0 reports a wrong file name in
    # the metadata as an error, calls the PDF invalid, and still exits 0. So
    # all three have to be valid, with no error reported. A run that crashed
    # has no verdict, and is a failure of the check rather than of the file.
    verdicts = re.findall(r'<summary status="(\w+)"', run.stdout)
    if not verdicts:
        sys.exit(f"Mustang gave no verdict on {path}:\n{run.stdout}{run.stderr}")
    valid = (run.returncode == 0 and verdicts == ["valid"] * 3
             and "<error" not in run.stdout)
    return valid, run.stdout


def broken_copies():
    """Writes a damaged copy per fault, as {fault: path}."""
    import pikepdf

    def in_xml(old, new):
        def change(pdf):
            stream = pdf.Root.AF[0].EF.F
            replace(stream, old, new)
        return change

    def in_metadata(old, new):
        return lambda pdf: replace(pdf.Root.Metadata, old, new)

    def replace(stream, old, new):
        data = stream.read_bytes()
        if data.count(old) != 1:
            sys.exit(f"self-test: {old} is not in the example exactly once")
        stream.write(data.replace(old, new))

    def rename(pdf):
        spec = pdf.Root.AF[0]
        spec.F = spec.UF = pikepdf.String("invoice.xml")
        pdf.Root.Names.EmbeddedFiles.Names[0] = pikepdf.String("invoice.xml")

    def drop_af(pdf):
        del pdf.Root["/AF"]

    faults = {
        "wrong total": in_xml(b"<ram:GrandTotalAmount>2023.00<",
                              b"<ram:GrandTotalAmount>2023.01<"),
        "no invoice number": in_xml(b"<ram:ID>NGI-2026-0418</ram:ID>", b""),
        "level not in the standard": in_metadata(b">EN 16931</fx", b">COMFORTABLE</fx"),
        "file name differs from the metadata": in_metadata(b">factur-x.xml</fx",
                                                           b">other.xml</fx"),
        "no version in the metadata": in_metadata(b"<fx:Version>1.0</fx:Version>", b""),
        "attachment under another name": rename,
        "not associated with the document": drop_af,
    }

    WORK.mkdir(parents=True, exist_ok=True)
    copies = {}
    for number, (fault, change) in enumerate(faults.items(), start=1):
        copies[fault] = WORK / f"broken-{number}.pdf"
        with pikepdf.open(EXAMPLE) as pdf:
            change(pdf)
            pdf.save(copies[fault])
    return copies


def main(arguments):
    if arguments not in ([], ["--self-test"]):
        print(__doc__)
        return 2

    build()

    if not arguments:
        valid, report = validate(EXAMPLE)
        print(f"{'PASS' if valid else 'FAIL'}  {EXAMPLE.as_posix()}, in Mustang 2.27.0")
        if not valid:
            print(report)
        return 0 if valid else 1

    copies = broken_copies()
    # Three at a time: each is a Java process of up to 1 GB.
    with ThreadPoolExecutor(3) as pool:
        verdicts = dict(zip(copies, pool.map(validate, copies.values())))
    for fault, (valid, _report) in verdicts.items():
        print(f"{'FAIL' if valid else 'PASS'}  self-test, {fault}: "
              f"{'accepted' if valid else 'rejected'}")
    return 1 if any(valid for valid, _report in verdicts.values()) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
