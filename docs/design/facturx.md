# Electronic invoices: file attachments and Factur-X

Status: **draft**. Nothing described here is implemented. The values under
[To confirm](#to-confirm-against-the-specification) have to be checked against
the specification before any code is written.

## The case

Factur-X, called ZUGFeRD in Germany, is one invoice in two forms in one file:
a PDF a person reads, and the same invoice as XML a machine reads, embedded in
it. The container is PDF/A-3. France requires businesses to use electronic
invoicing from
[1 September 2026](https://www.impots.gouv.fr/facturation-electronique-et-plateformes-agreees),
Germany is phasing it in, and the EU's VAT in the Digital Age package extends
it to trade between member states. The legal dates belong in no other document
of this project until each has been read in its official text.

The current version is
[Factur-X 1.10 / ZUGFeRD 2.6](https://fnfe-mpe.org/factur-x/factur-x_en/),
published on 8 December 2026, to apply from 4 January 2027.

Tincture already writes the hard parts: PDF/A-3 with XMP, embedded fonts,
tagging and signatures. `set_pdf_a/2` accepts `:a3b`, `:a3u` and `:a3a`. But
Tincture cannot embed a file, which is the one thing part 3 adds.

## Scope

Two layers, both in the core, since neither needs a dependency:

1. **File attachments**, for any PDF.
2. **Factur-X**, which attaches invoice XML the way the standard requires and
   writes the metadata that announces it.

**Not in scope: producing or validating the XML.** The caller supplies it.
Building it from invoice data, and checking it against EN 16931's schemas and
business rules, needs an XML library and follows its own release calendar. By
the [packaging rule](../../ROADMAP.md#how-this-is-packaged) that is a
satellite package.

Tincture cannot see whether the printed invoice and the XML agree. The
documentation has to say that this is the caller's responsibility.

## Layer 1: attachments

    Tincture.attach_file(pdf, "terms.csv", bytes,
      mime_type: "text/csv",
      relationship: :supplement,
      description: "Price list",
      modified: ~U[2026-12-22 09:00:00Z])

What makes it an attachment is what connects it to the document, so each
connection gets a test of its own:

| From | To | Needed by |
|---|---|---|
| catalog `/Names /EmbeddedFiles`, a name tree in byte order | the file specification | viewers, to list it |
| catalog `/AF` | the file specification | PDF/A-3 6.8-4 |
| file specification `/EF`, both `/F` and `/UF` | the embedded file stream | reading the bytes |

The file specification carries `/F`, `/UF` (6.8-2) and `/AFRelationship`
(6.8-3), and the stream its MIME type as `/Subtype` (6.8-1). Clause numbers
are those of veraPDF's PDF/A-3B profile, ISO 19005-3.

Behaviour:

- **`:mime_type` and `:relationship` are required.** A default for either
  would be a claim about a file Tincture has not looked at.
- **`:modified` is never filled in from the clock.** Output is deterministic
  today, and stays so.
- **A second attachment with the same name raises.**
- **PDF/A-2 refuses an attachment** at `export/2`. Part 2 allows only
  embedded files that are themselves PDF/A, which Tincture does not check.
- **Encryption and compression** treat the stream like any other.
- **A signature covers it**, being over the whole file.

## Layer 2: Factur-X

    pdf
    |> Tincture.set_pdf_a(:a3a)
    |> Tincture.attach_facturx(xml)

It attaches the XML under the standard's file name, and adds to the XMP the
Factur-X properties (document type, file name, version, conformance level) and
the PDF/A extension schema describing them. Without that schema the
properties break PDF/A, as `pdfuaid` would. The two schemas have to share one
`pdfaExtension:schemas` bag.

- **The profile is read from the XML**, from its guideline identifier, and not
  asked for. A profile given twice can differ, and then the metadata
  announces an invoice the XML is not. The identifier can be found without an
  XML library, but only if exactly one is present; otherwise it raises.
- **An unknown identifier raises**, naming it and the ones supported.
- **`export/2` refuses** a Factur-X document whose PDF/A level is not part 3.
- **One invoice per document.** A second call raises.

## Compatibility

Both functions are new. No existing function changes, and a document that
attaches nothing is written byte for byte as before: the committed examples
prove it by not changing.

## Checking it

No existing document embeds a file, so no rule about embedded files has ever
run. A new example, `facturx.pdf`, tagged and at PDF/A-3a, joins the
committed ones, and CI checks it with:

| Check | What it shows |
|---|---|
| veraPDF, `3a`, `3b`, `3u` and `ua1` | the container conforms |
| [Mustang](https://www.mustangproject.org/commandline/), Apache-2.0, command line | the hybrid as a whole: PDF/A-3, XMP, and the XML against EN 16931. It exits non-zero on an invalid file |
| pikepdf, reading the attachment back | the embedded bytes equal the input, through each connection in the table above |
| broken copies: no `/AF`, wrong file name, wrong level in the XMP | each check can fail |

Mustang's page names ZUGFeRD 2.4 as its newest supported version. Whether it
accepts 2.6 has to be tried before it becomes a gate.

The example's XML is written for the project, or taken from a sample whose
licence allows redistribution.

A pass is evidence about the example. The documentation may say that Tincture
writes Factur-X files these tools accept, not that a caller's invoice is
legally valid.

## To confirm against the specification

The values below come from earlier versions, as implemented in Mustang 2.x.

| Value | Expected | Why it may differ |
|---|---|---|
| File name | `factur-x.xml` | an XRechnung profile may use another |
| MIME type | `text/xml` | |
| `/AFRelationship` | `Alternative`; `Data` for MINIMUM and BASIC WL | French usage has differed, with `Data` or `Source` |
| XMP namespace | `urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#`, prefix `fx` | |
| `Version` | `1.0` | |
| `ConformanceLevel` | the profile's name | the exact spelling of `EN 16931` and `BASIC WL` |
| Guideline identifiers | `urn:cen.eu:en16931:2017` and those built on it | 2.6 follows EN 16931-1:2026, so the year may have changed |
| PDF/A-3 levels allowed | a, b and u | |

## Stages

1. The table above, from the specification.
2. `attach_file/4`, with its tests and an example at PDF/A-3.
3. `attach_facturx/2`, the invoice example, and Mustang in CI.
4. Documentation, and the README's claims, from the CI results.

This targets the release after 0.5.0. It is new API, so it does not hold up
0.5.0, and 0.5.0's stream compression has to be in place first.
