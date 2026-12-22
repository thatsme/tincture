# Architecture

Tincture turns a description of a document into the bytes of a PDF file, in
Elixir and Erlang/OTP alone. This is how the parts fit together, and where the
standards it claims are enforced and checked.

## Layers

Each layer is usable on its own; the one above it is a convenience.

```mermaid
flowchart TD
    A["Tincture<br/>the public API: drawing, text, links, forms,<br/>tagging, attachments, electronic invoices, signing"] --> B
    B["Tincture.Layout<br/>boxes, tables, page templates"] --> C
    C["Tincture.Typography<br/>hyphenation, line breaking, kerning"] --> D
    D["Tincture.PDF<br/>document state, conformance checks, serialisation"] --> E
    E["Tincture.Font<br/>TrueType, OpenType and CFF parsing"]
```

## A document is a value

`Tincture.new/0` returns a struct, and every call takes one and returns
another. No process holds a document, so documents can be built concurrently,
kept, compared and tested without any being written.

Two things are cached for the life of the VM, in `:persistent_term`: the font
metrics and the hyphenation patterns, both read from `priv/` on first use.

The same document exports to the same bytes. Nothing is read from the clock:
where a standard asks for a date, the caller gives it. The exceptions are
encryption, which needs random keys, and signing.

## Export

`export/2` is where the document becomes a file. It checks first, and writes
only if every check passes.

```mermaid
flowchart TD
    S["Document struct"] --> F{"Carries an invoice?<br/>It must be PDF/A-3"}
    F --> P{"Claims PDF/A?<br/>Fonts, encryption, buttons,<br/>attachments, tagging"}
    P --> U{"Claims accessibility?<br/>PDF/UA rules"}
    U --> O["Numbered objects:<br/>pages, fonts, images, forms, links,<br/>structure, metadata, attachments"]
    O --> W["Compressed, encrypted if asked,<br/>and given its cross-reference table"]
    W --> G["Signed, if asked"]
```

- **A claim is refused when Tincture can see it is false.** `set_pdf_a/2`
  writes a claim into the file, so a document that breaks a rule raises,
  naming every violation. `enforce: false` exports it anyway and logs them.
- **Passing these checks is not conformance.** They cover what can be known
  from the struct. The finished file is what a validator judges.
- **Signing comes last**, because a signature covers the file's own bytes.
  `Tincture.PDF.Sign` reserves space, measures the offsets, and writes the
  signature into it without moving anything.

## Attachments and electronic invoices

An attached file is useful only if a reader can reach it, so each one is
connected to the document twice:

```mermaid
flowchart LR
    C["Catalog"] -->|"/Names /EmbeddedFiles"| S["File specification<br/>name and relationship"]
    C -->|"/AF"| S
    S -->|"/EF"| B["Embedded file<br/>the bytes, type and date"]
    C -->|"/Metadata"| M["XMP metadata<br/>profile, file name, version"]
    M -. "names" .-> S
```

`attach_file/4` writes the first three connections: viewers list a file by the
name tree, and PDF/A-3 requires `/AF`. `attach_facturx/3` is built on it, and
adds the metadata that announces the file as an invoice.

The invoice's profile is read from the XML and never asked for, so the
metadata cannot contradict the invoice. Producing the XML stays outside the
library: it needs an XML toolkit, and follows a release calendar of its own.

The [guide](guides/electronic-invoices.md) shows how to use it, and the
[design document](https://github.com/thatsme/tincture/blob/main/docs/design/facturx.md)
gives the values the standard fixes.

## How the output is checked

Tests cover the code. The files it writes are checked by programs that share
no code with it, in CI on every push:

| Tool | Checks |
|---|---|
| veraPDF | PDF/A and PDF/UA, on every example that claims them |
| Mustang | an electronic invoice in every profile: the PDF, its metadata, and the XML against its business rules |
| PDFium and pdf.js | that form fields draw, and that text can be extracted, as in Chrome, Edge and Firefox |
| pikepdf and qpdf | that every example is sound PDF, and that attached files read back as they went in |
| OpenSSL | the signatures, and that a tampered copy fails |

The PDF tools run in containers with pinned versions, set in
[`scripts/compose.yaml`](https://github.com/thatsme/tincture/blob/main/scripts/compose.yaml),
so a local run is the same as CI's. CI also builds the Hex package and uses it
from a new project.

No single tool is enough. veraPDF judges the PDF and does not read the invoice
in it; Mustang reads the invoice, and accepts metadata that names the wrong
profile. So each tool is also given files it has to reject, and what they all
accept wrongly gets a check in this repository: `ua_check.py` for
accessibility, `invoice_check.py` for invoices. What only a person can judge,
such as reading order, is kept as a reviewed record, and a change to it fails. The README has the
[results for invoices](../README.md#electronic-invoices-checked-with-mustang).

A validator only judges what a file contains. The
[README](../README.md#what-the-validated-documents-actually-exercise) lists
which constructs the validated documents contain, and which they do not.

## Dependencies

The core has none, and `:telemetry` is optional. A feature that needs a
dependency belongs in a separate package: the
[roadmap](../ROADMAP.md#how-this-is-packaged) has the rule and the reasons.
