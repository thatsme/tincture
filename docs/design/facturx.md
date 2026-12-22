# Electronic invoices: file attachments and Factur-X

Status: **implemented**, for the release after 0.5.0. The values it gives were
read from the Factur-X 1.10 specification and checked against the sample
invoices published with it.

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
    |> Tincture.attach_facturx(xml, modified: ~U[2026-12-22 09:00:00Z])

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
- **`:modified` is required.** The specification asks for the embedded file's
  modification date (6.2), and Tincture does not read the clock.
- **The relationship follows the profile**, as in the table below. For BASIC,
  EN 16931 and EXTENDED, `:relationship` accepts `:source` or `:data` as well,
  which French usage allows and German usage does not. `:alternative`, the
  default, is allowed in both.
- **`export/2` refuses** a Factur-X document whose PDF/A level is not part 3.
- **One invoice per document.** A second call raises.

## Compatibility

Both functions are new. No existing function changes, and a document that
attaches nothing is written byte for byte as before: the committed examples
prove it by not changing.

## Checking it

Before layer 1 no document embedded a file, so no rule about embedded files
had run. A new example, `facturx.pdf`, tagged and at PDF/A-3a, joins the
committed ones, and CI checks it with:

| Check | What it shows |
|---|---|
| veraPDF, `3a`, `3b`, `3u` and `ua1` | the container conforms |
| [Mustang](https://www.mustangproject.org/commandline/), Apache-2.0, command line | the hybrid as a whole: PDF/A-3, XMP, and the XML against EN 16931 |
| pikepdf and PDFium, reading the attachments of `attached_files.pdf` back | the embedded bytes equal the input, through each connection in the table above |
| Mustang, on an invoice in every other profile, from `test/fixtures/invoices/` | each profile's rules have run |
| `scripts/invoice_check.py` | what Mustang and veraPDF accept wrongly: BR-HYBRID-11, -15 and -17 |
| broken copies: no `/AF`, wrong file name, wrong level in the XMP | each check can fail |

Mustang 2.27.0 supports ZUGFeRD 2.6, and accepts the official samples tried,
eight across all six profiles. Its exit status cannot be trusted alone: a file
whose metadata is wrong is reported with an error and an invalid PDF, and still
exits 0. `scripts/facturx_check.exs` requires each of its verdicts to be valid.
It runs in a container, `scripts/mustang/Dockerfile`.

The example's XML is written for the project. The specification is under
Apache 2.0, but the samples carry a licence of their own, so none is copied.

A pass is evidence about the example. The documentation may say that Tincture
writes Factur-X files these tools accept, not that a caller's invoice is
legally valid.

## The values

From the Factur-X 1.10 specification, chapters 5.3, 6.2, 6.3 and 7.7. All
65 sample PDFs published with it carry these values; four of them are for
MINIMUM and BASIC WL, and marked as no longer supported.

| Profile, as `fx:ConformanceLevel` | Guideline identifier in the XML | `/AFRelationship` |
|---|---|---|
| `MINIMUM` | `urn:factur-x.eu:1p0:minimum` | `Data` |
| `BASIC WL` | `urn:factur-x.eu:1p0:basicwl` | `Data` |
| `BASIC` | `urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:basic` | `Alternative` |
| `EN 16931` | `urn:cen.eu:en16931:2017` | `Alternative` |
| `EXTENDED` | `urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:extended` | `Alternative` |
| `XRECHNUNG` | `urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0` | `Alternative` |

| | Factur-X profiles | XRECHNUNG |
|---|---|---|
| File name, in `/F`, `/UF` and `fx:DocumentFileName` | `factur-x.xml` | `xrechnung.xml` |
| `fx:Version` | `1.0` | the XRechnung version, `3.0` |

For all of them: the MIME type is `text/xml`, `fx:DocumentType` is `INVOICE`,
and the namespace is `urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#`
with the prefix `fx`. Any PDF/A-3 level is allowed, and 3a is recommended, for
accessibility.

MINIMUM and BASIC WL do not meet Germany's requirement for an electronic
invoice (5.3.3), which the documentation has to say.

**EXTENDED-CTC-FR is not a Factur-X profile to add.** France's mandate uses
this subset of EXTENDED, defined in the AFNOR standard XP Z12-012. Annex A of
its version 1.5 (December 2026, published by
[FNFE-MPE](https://fnfe-mpe.org/)) gives the guideline identifier (BT-24) by
container:

| Container | Identifier |
|---|---|
| CII file on its own | `urn:cen.eu:en16931:2017#conformant#urn.cpro.gouv.fr:1p0:extended-ctc-fr` |
| Factur-X | `urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:extended` |

So a French extended invoice is attached as EXTENDED, with `EXTENDED` as its
`fx:ConformanceLevel`. The annexes' 14 example Factur-X files agree: 8 are
EXTENDED, 6 are EN 16931, and none carries the French identifier. XML that
does carry it raises, with an error naming the identifier a PDF needs.
Tincture does not rewrite it: the XML is embedded as given.

## The specification's own rules

Annex 4.g numbers the requirements on the hybrid file. These become the test
list:

| Rules | Subject | Kept by |
|---|---|---|
| BR-HYBRID-02 | the file is PDF/A-3 | `export/2` refuses otherwise; veraPDF |
| BR-HYBRID-03 to -10 | extension schema, namespace, and the four `fx` properties | written by the library; tests, Mustang |
| BR-HYBRID-11 to -14 | relationship, embedding, and the file name matching the metadata | written by the library; tests, Mustang |
| BR-HYBRID-15 | the level matches the XML's profile | read from the XML; `invoice_check.py`, since Mustang accepts a mismatch |
| BR-HYBRID-16 | exactly one invoice | a second call raises |
| BR-HYBRID-17, -18 | the PDF and the XML say the same | **the caller**; documented |
| BR-HYBRID-19 | supporting files use a permitted format, with the right MIME type | **the caller**; documented |

## Stages

1. ~~The values, from the specification.~~ Done, above.
2. ~~`attach_file/4`, with its tests and an example at PDF/A-3.~~ Done:
   `examples/attached_files.exs`, at 3b and 3u. It is not tagged; the invoice
   example will be the one at 3a and PDF/UA-1.
3. ~~`attach_facturx/3`, the invoice example, and Mustang in CI.~~ Done:
   `examples/facturx.exs`.
4. ~~Documentation, and the README's claims, from the CI results.~~ Done.

This targets the release after 0.5.0. It is new API, so it does not hold up
0.5.0, and 0.5.0's stream compression has to be in place first.
