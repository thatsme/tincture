# Tincture

Typographic-quality PDF generation for Elixir, with no runtime dependencies:
invoices, including Factur-X and ZUGFeRD electronic invoices, statements,
reports, letters and forms, accessible and archival.

No Chrome, no wkhtmltopdf, no NIFs, no ports. Font parsing, subsetting,
hyphenation, line breaking, PDF serialisation, encryption and signing are all
Elixir and Erlang/OTP. It runs anywhere the BEAM runs.

```elixir
Tincture.new()
|> Tincture.page_size(:a4)
|> Tincture.register_ttf_font("Body", "Georgia.ttf")
|> Tincture.set_font("Body", 11)
|> Tincture.text_paragraph(50, 700, RichText.from_plain(text, font: "Body", size: 11), 495,
     align: :justified, line_break: :optimal)
|> Tincture.export()
```

An application that makes many documents with the same fonts can register them
once: [the guide](docs/guides/many-documents.md) shows how, and what it saves.

Tincture is a **fork of [ex_guten](https://github.com/hwatkins/ex_guten)** by
Hugh Watkins (MIT), itself an Elixir port of Joe Armstrong's Erlang
[erlguten](https://github.com/CarlWright/NGerlguten). Most of the engine is his
work, carried forward here — see [Heritage](#heritage) and [NOTICE](NOTICE).

## Electronic invoices

Factur-X, called ZUGFeRD in Germany, is one invoice in two forms in one file:
a page a person reads, and XML that accounting software reads, embedded in it.
Tincture draws the page, embeds the XML the application supplies, and writes
the metadata that announces it:

```elixir
pdf
|> Tincture.set_pdf_a(:a3a)
|> Tincture.attach_facturx(xml, modified: ~U[2026-12-22 09:00:00Z])
|> Tincture.save("invoice.pdf")
```

- **Factur-X 1.10 / ZUGFeRD 2.6**, in every profile: MINIMUM, BASIC WL, BASIC,
  EN 16931, named after the European standard for electronic invoices, and
  EXTENDED; and XRechnung 3.0. The profile is read from the XML, so the
  metadata cannot name another. Tincture does not check the XML against any of
  them.
- **Accessible and archival at once.** The example invoice is PDF/A-3a and
  PDF/UA-1.
- **Checked by an invoice validator**, [Mustang](#electronic-invoices-checked-with-mustang),
  in every profile on every commit, as well as by veraPDF.
- **Supporting documents**, such as a timesheet, go in with `attach_file/4`.

Producing and validating the XML is the application's part.
[The guide](docs/guides/electronic-invoices.md) covers the whole path, from a
complete example to validating the result.

## Checked against real validators

Standards conformance is easy to claim and easy to get subtly wrong, so it is
checked with independent tools rather than asserted. Conformance belongs to a
document, not a library, so every result below names the document it was
measured on.

[veraPDF](https://verapdf.org) 1.30.2 runs in CI on every commit, against
these documents as the examples regenerate them; the same job fails if any of
them differs from its committed bytes. Each passes on every commit; the counts
are as measured at 0.5.11:

| Standard | Document | Passes veraPDF 1.30.2 in CI on every commit; at 0.5.11 |
|---|---|---|
| **PDF/UA-1** (accessibility, ISO 14289-1) | `compliant.pdf` | 106 of 106 rules, 2864 of 2864 checks |
| | `accessible.pdf` | 106 of 106 rules, 1686 of 1686 checks |
| | `hyphenated.pdf` | 106 of 106 rules, 4311 of 4311 checks |
| | `archival.pdf` | 106 of 106 rules, 2496 of 2496 checks |
| | `archival_form.pdf` | 106 of 106 rules, 1401 of 1401 checks |
| | `tagged_form.pdf` | 106 of 106 rules, 1411 of 1411 checks |
| | `signed_archival.pdf` | 106 of 106 rules, 946 of 946 checks |
| | `facturx.pdf` | 106 of 106 rules, 2742 of 2742 checks |
| | `linked/Main-report.pdf` | 106 of 106 rules, 830 of 830 checks |
| | `linked/Attached documents/Appendix-A.pdf` | 106 of 106 rules, 3761 of 3761 checks |
| **PDF/A-2b** (archival, ISO 19005-2) | `archival.pdf` | 144 of 144 rules, 3488 of 3488 checks |
| | `archival_form.pdf` | 144 of 144 rules, 6884 of 6884 checks |
| | `signed_archival.pdf` | 144 of 144 rules, 1562 of 1562 checks |
| **PDF/A-2u** (archival, text extractable) | `archival.pdf` | 146 of 146 rules, 4170 of 4170 checks |
| | `archival_form.pdf` | 146 of 146 rules, 7276 of 7276 checks |
| | `signed_archival.pdf` | 146 of 146 rules, 1866 of 1866 checks |
| **PDF/A-2a** (accessible archival) | `archival.pdf` | 153 of 153 rules, 4514 of 4514 checks |
| | `archival_form.pdf` | 153 of 153 rules, 7475 of 7475 checks |
| | `signed_archival.pdf` | 153 of 153 rules, 2021 of 2021 checks |
| **PDF/A-3b** (archival with attachments, ISO 19005-3) | `attached_files.pdf` | 146 of 146 rules, 1175 of 1175 checks |
| | `facturx.pdf` | 146 of 146 rules, 3322 of 3322 checks |
| **PDF/A-3u** | `attached_files.pdf` | 148 of 148 rules, 1305 of 1305 checks |
| | `facturx.pdf` | 148 of 148 rules, 4036 of 4036 checks |
| **PDF/A-3a** | `facturx.pdf` | 155 of 155 rules, 4396 of 4396 checks |

### What "106 of 106" means

It means that veraPDF found nothing wrong in these files with any of its
PDF/UA-1 rules. It does not mean that every document made with Tincture
conforms, and two things limit it even for these:

- **Rules with nothing to check.** 88 of the 106 rules had something to check
  in these ten documents. The other 18 had nothing to check: `7.1-5`,
  `7.2-7`, `7.2-26`, `7.2-27`, `7.2-28`, `7.2-38`, `7.4.4-2`, `7.7-1`,
  `7.10-1`, `7.10-2`, `7.16-1`, `7.18.2-1`, `7.18.6.2-1`, `7.18.6.2-2`,
  `7.18.8-1`, `7.21.3.3-2`, `7.21.3.3-3`, `7.21.4.2-1`. A rule with nothing to
  check counts as passed, so for those 18 the table says nothing.
- **What no program can judge.** Whether a tag suits its text, and whether the
  reading order makes sense, takes a person.

So the checks are checked too. The
[Matterhorn Protocol](https://taggedpdfschool.pdfa.org/matterhorn), from the
PDF Association, lists 136 ways to fail PDF/UA-1: 87 a machine can judge, 47 a
person has to, and 2 that cannot be tested, because there the protocol says
that no specific test is required: 23-001, on digital signatures, and 27-001,
on navigation.

On every commit, CI breaks copies of the examples on purpose, at least one for
each of the other 134 faults, and fails unless the damage is noticed. The
examples themselves have none of these faults that the checks can see:

| Noticed by | Faults put in on purpose |
|---|---|
| veraPDF, an independent validator | 78 |
| [`ua_check.py`](https://github.com/thatsme/tincture/blob/main/scripts/ua_check.py), this project's own script, for what veraPDF misses and what Tincture never writes | 22 |
| [the reading records](https://github.com/thatsme/tincture/tree/main/test/fixtures/reading), also this project's own: each document's tags, in order, with their text, as a screen reader is given them | 34 |

veraPDF passes the files for 18 of the 22, and for 31 of the 34: without the
project's own checks, nothing here would report those 49 faults. For the other
7 veraPDF reports something too. One of its own 78 it notices by giving an
error instead of a verdict.

For the last 34, CI fails when a document no longer reads as recorded. That
shows a change. It does not show that the recorded reading is a good one, which
is why the records are public.

Writing them found a fault veraPDF had passed: until 0.5.0, the running
header and footer of a tagged document did not say that they were one (clause
7.8).

**To repeat it** takes Git and Docker. The first command runs only veraPDF, on
a committed file; the second makes and checks the faulty ones:

    docker compose -f scripts/compose.yaml run --rm verapdf --flavour ua1 examples/output/compliant.pdf
    sh scripts/matterhorn_check.sh

### Electronic invoices, checked with Mustang

A valid PDF is not yet a valid invoice: veraPDF does not read the XML inside.
[Mustang](https://www.mustangproject.org) 2.27.0, an open-source validator for
Factur-X and ZUGFeRD, does. On every commit it checks `facturx.pdf`, whose
profile is EN 16931, and an invoice in each of the others, MINIMUM, BASIC WL,
BASIC, EXTENDED and XRechnung: the PDF, the metadata, and the XML against the
schema and business rules of its profile, sums included. A warning fails the
build.

CI also damages the example, one fault at a time, and requires these results:

| Fault | veraPDF | Mustang | Own check |
|---|---|---|---|
| a total that does not add up | accepts | **rejects** | |
| no invoice number | accepts | **rejects** | |
| a profile name that does not exist in the metadata | accepts | **rejects** | |
| another file name in the metadata | accepts | **rejects** | |
| no version in the metadata | accepts | **rejects** | |
| the XML attached under another name | accepts | **rejects** | |
| the XML not associated with the document | **rejects** | **rejects** | |
| the metadata names another profile than the XML | accepts | accepts | **rejects** |
| the wrong relationship for the profile | accepts | accepts | **rejects** |
| the page shows another total than the XML | accepts | accepts | **rejects** |

The last three are why there is a check of our own,
[`scripts/invoice_check.py`](https://github.com/thatsme/tincture/blob/main/scripts/invoice_check.py).
Two of them `attach_facturx/3` prevents: it reads the profile from the XML and
takes the relationship from it. The third is up to the application, since
Tincture cannot see whether the page and the XML agree.

These are results about these files. Whether an invoice is correct, and
legally valid, depends on the XML it is given.

### Accessibility beyond veraPDF

`ua_check.py` runs in CI on every PDF/UA document above. It is written for this
project, so it is not an independent opinion, and it shares no code with the
library. Besides the faults above, it checks:

- **text contrast**, against WCAG 2's 4.5:1 and 3:1, form fields included;
- **defects earlier versions of these files had** and veraPDF passed, such as a
  figure with no bounding box, or headings with no outline.

It reports two things on `compliant.pdf` that PDF/UA-1 does not require and are
a known gap: its footnote `Note` is not referenced by a `Link`, and contains no
`Lbl`. The [roadmap](ROADMAP.md#1-accessibility--tagged-pdf-pdfua) has the
history.

### Signatures and reports

**PKCS#7 detached signatures**: the test suite verifies SHA-256, SHA-384 and
SHA-512 signatures with an independent verifier that shares no code with the
signer. CI verifies `signed.pdf` and `signed_archival.pdf` with
`openssl cms -verify` on every commit, and checks that a tampered copy of each
fails. That checks the signature's integrity only: the examples' certificates
are self-signed, so chain trust is not checked. `signed_archival.pdf` is a
signed PDF/A-2a document, and veraPDF's three PDF/A-2 signature rules run on
it: the byte range covers the whole file but the signature, the signature
carries the signer's certificate, and it has a single signer.

The veraPDF reports are uploaded as a build artifact on every run, and the
release checklist attaches them to the GitHub release, so the claim is
checkable without taking anyone's word for it. Reproduce them yourself — the
documents are committed:

```bash
verapdf --flavour ua1 examples/output/compliant.pdf
verapdf --flavour 2a  examples/output/archival.pdf

# A cross-document set: a report and the appendix it links into, both tagged.
verapdf --flavour ua1 "examples/output/linked/Main-report.pdf"
verapdf --flavour ua1 "examples/output/linked/Attached documents/Appendix-A.pdf"
```

CI validates every row of the table on every push, not only these.

Validation earned its place, and keeps earning it. The first run found five
defects the 1,200 tests of the time had not — among them every content stream
declaring a `/Length` one byte too large, and `/Scope` on table headers written
somewhere readers ignore. Since then it has found link annotations unreachable
from the structure tree, links with no alternate description, `Note` elements
with no `/ID`, and — by asking what the validated documents *do not* contain —
four heading levels that had never been checked at all. All are in
[CHANGELOG.md](CHANGELOG.md).

A clean run says only as much as the documents you ran it on. veraPDF *does*
check that a link annotation is nested in a `/Link` element and carries an
alternate description — both are machine rules, ISO 14289-1 clause 7.18.5,
tests 1 and 2 in veraPDF 1.30.2's PDF/UA-1 profile.
Tincture passed 106/106 for two releases while getting the first of those
wrong, because `compliant.pdf` contained no link annotations: a rule with
nothing to match counts as passed, so the score was full marks on a paper that
never asked the question. The gap was in the corpus, not the validator. It now
carries a tagged link.

Read the table as "these rules held on these documents". Whether the corpus
exercises the feature you care about is a separate question, and the one worth
asking — so here is the answer, kept honest by a test that fails when it drifts:

### What the validated documents actually exercise

Of the 38 structure types Tincture can emit, the validated corpus emits **20**:

`Caption` `Document` `Figure` `Form` `H1` `H2` `L` `LBody` `LI` `Lbl` `Link`
`Note` `P` `Sect` `TBody` `TD` `TH` `THead` `TR` `Table`

The other **18** have never been through a validator. Their PDF/UA rules have
never run against Tincture's output, so a clean run says nothing about them:

`Art` `BlockQuote` `Code` `Div` `Formula` `H` `H3` `H4` `H5` `H6` `Index`
`Part` `Quote` `Reference` `Span` `TFoot` `TOC` `TOCI`

`Form` is the newest covered: the tagged form examples own each of their
widgets with one, so the clause 7.18 rules for widgets run against the
corpus.

`H3`–`H6` are unexercised rather than known-bad: clause 7.4's heading-nesting
rules have only ever been run two levels deep.

This list is the honest scope of the conformance claim above. It is meant to
shrink.

## Install

```elixir
# mix.exs
{:tincture, "~> 0.5.11"}
```

Upgrading from 0.3.x: 0.4.0 turns the 0.3.x deprecation warnings into
errors, and adds a few refusals of its own. The
[CHANGELOG](CHANGELOG.md#upgrading-from-03x) lists each one with its message
and what to do instead.

Upgrading from 0.4.x: 0.5.0 compresses every document's streams, so its bytes
change, and `export/2` and `save/3` raise on an option they do not know. The
[CHANGELOG](CHANGELOG.md#upgrading-from-04x) says what a test suite will see
and what to do.

Upgrading from 0.5.0: a document with an OpenType (`.otf`) font changes its
bytes, and a font that cannot be drawn correctly, a variable (CFF2) `.otf`
among them, raises. The [CHANGELOG](CHANGELOG.md#upgrading-from-050) lists each
case and what to do.

Upgrading from 0.5.1: text in a form field with an embedded font moves, and an
automatic size changes, because the field now uses the font's line height. The
[CHANGELOG](CHANGELOG.md#upgrading-from-051) says which other documents change.

Upgrading from 0.5.7: text in a `Layout.Box` or in the body of a
`Layout.Template` moves down, to stand inside its box, and a template without a
`:page_size` takes the size of the document and not Letter. The
[CHANGELOG](CHANGELOG.md#upgrading-from-057) lists the other changes, and has a
section of this kind for each release between that changes a document.

[Docs on HexDocs](https://hexdocs.pm/tincture). `0.x` is deliberate: the engine
is mature and the standards output is checked by the validators above, but the
API under this name is new and may still move before 1.0.

At 0.5.11: 2,217 tests · coverage: CI fails below 80%; 93.3% in CI at 0.5.11
· Credo `--strict` clean,
with pre-existing findings in `lib/` exempted inline one by one and `test/` and
`scripts/` exempt from the structural checks · Dialyzer clean · CI on Elixir
1.16–1.19.

## What it does

**Text and typography** — Knuth-Plass global line breaking, justification with
configurable widow, orphan and hyphen penalties, GPOS kerning, GSUB ligatures,
basic bidi. With `hyphenate: :en_gb` words are divided at the ends of lines, by
TeX's patterns for British English, Danish, Finnish, Norwegian and Swedish; it is
off by default, and there are no patterns for other languages.

<a id="known-defect"></a>

**Known defect:** in `text_paragraph/6` two options make a line wider or narrower
than Tincture measured it, so right-aligned, centred and justified text can miss
its margin. With `fallback_fonts:`, a character drawn in a fallback font is
measured in the font that was asked for, where it may have no width: up to 8.6
points off at size 10 in the texts tried, and more with more such characters in
the line. With `shaping:` (`:latin_ligatures` or `:gsub_ligatures`), a ligature is
measured as its letters: up to 1.9 points. A fix is planned for 0.5.13. Until
then, a paragraph in one font that has all its characters, without `shaping:`, is
not affected.

**Fonts** — the standard 14, plus TrueType and OpenType embedding with
**subsetting on by default**, typically 70–90% off an embedded font. Full
`cmap`, `glyf`, `CFF`, `name` and `OS/2` parsing.

**Layout** — text boxes with flow and spill, multi-column flow, tables with
automatic column widths, page templates with headers, footers and numbering,
XML-driven documents.

**Graphics** — lines, rectangles, circles and Bézier paths with fill, stroke and
clip; axial and radial gradients with any number of stops; constant alpha on
fill and stroke; JPEG and PNG embedding with alpha.

**Documents** — metadata, bookmarks, hyperlinks, links into another PDF file
at a given page, interactive forms (text, choice, checkbox, radio group, push
button, signature), AES-256 encryption.

**Output** — every stream is Flate-compressed except the XMP metadata, which
stays readable to tools that do not parse PDF. On the committed examples that
is 45% of the uncompressed size. `export(pdf, compress: false)` writes the
streams as they are, for reading a file by eye or comparing it byte for byte.

Every form field carries its own appearance stream, so it displays the same in
every viewer and in print; an invisible signature field, which draws nothing,
is the one exception. Fields may use embedded fonts. A form can be tagged, each
widget owned by a `Form` structure element, and archival: a form or a signed
document can be PDF/A-2a and PDF/UA-1 at once.

Four limitations sit in the viewer, not the file, and each is documented on
the function it concerns:

- when someone types characters a field's font cannot encode, PDFium (Chrome,
  Edge) draws them with a font of its own, unembedded and taken from the
  machine doing the editing, even when the field's embedded font has them
  (`text_field/7`);
- Acrobat Reader draws typed text in its own Myriad Pro, whatever embedded font
  the field has, and a character Myriad Pro lacks, such as `日`, as a crossed
  box; the value it saves is right (`text_field/7`);
- in Acrobat Reader, a dropdown whose options use characters outside WinAnsi,
  such as Greek, shows them garbled while the list is open; the stored value
  and the saved appearance are correct (`choice_field/7`);
- in Acrobat Reader, the field highlight covers an unsigned signature field on
  screen, so its `:label` shows in print only (`signature_field/7`).

A viewer that saves a filled form may remove the PDF/A identification and add
objects of its own: PDF/A describes the file Tincture writes, not the file
after someone has filled it in (`set_pdf_a/2`).

**Standards** — tagged PDF for accessibility, PDF/A archival output with a
built-in sRGB output intent, detached PKCS#7 digital signatures, file
attachments, and Factur-X (ZUGFeRD) electronic invoices from XML the caller
supplies.

**Operations** — telemetry spans per document, per page and per embedded font,
with `:telemetry` as an *optional* dependency so the zero-dependency position
holds.

## Examples

Runnable scripts, each with its PDF committed so you can see the output
without running anything. See [examples/README.md](https://github.com/thatsme/tincture/blob/main/examples/README.md).

```bash
mix examples
```

| | |
|---|---|
| [`facturx.exs`](https://github.com/thatsme/tincture/blob/main/examples/facturx.exs) | A Factur-X (ZUGFeRD) electronic invoice, tagged, at PDF/A-3a |
| [`attached_files.exs`](https://github.com/thatsme/tincture/blob/main/examples/attached_files.exs) | A PDF/A-3 price list with its data attached as a CSV file |
| [`gradient.exs`](https://github.com/thatsme/tincture/blob/main/examples/gradient.exs) | A report cover — axial and radial gradients, alpha, a watermark |
| [`invoice.exs`](https://github.com/thatsme/tincture/blob/main/examples/invoice.exs) | A commercial invoice — embedded fonts, a table, justified terms, a payment link |
| [`form.exs`](https://github.com/thatsme/tincture/blob/main/examples/form.exs) | Every interactive field type, each with a generated appearance |
| [`accessible.exs`](https://github.com/thatsme/tincture/blob/main/examples/accessible.exs) | A tagged report — headings, table scope, alt text |
| [`hyphenated.exs`](https://github.com/thatsme/tincture/blob/main/examples/hyphenated.exs) | One tagged text in three narrow columns, without and with hyphenation, and through the columns and pages of a template |
| [`compliant.exs`](https://github.com/thatsme/tincture/blob/main/examples/compliant.exs) | A PDF/UA template, annotated requirement by requirement |
| [`archival.exs`](https://github.com/thatsme/tincture/blob/main/examples/archival.exs) | PDF/A-2a and PDF/UA-1 in one document, with a PNG and a JPEG as figures |
| [`archival_form.exs`](https://github.com/thatsme/tincture/blob/main/examples/archival_form.exs) | An interactive form in a tagged PDF/A-2a document, also PDF/UA-1 |
| [`tagged_form.exs`](https://github.com/thatsme/tincture/blob/main/examples/tagged_form.exs) | An accessible form, PDF/UA-1: every field type, each widget owned by a `Form` element |
| [`signed.exs`](https://github.com/thatsme/tincture/blob/main/examples/signed.exs) | A digitally signed agreement |
| [`signed_archival.exs`](https://github.com/thatsme/tincture/blob/main/examples/signed_archival.exs) | A signed document that is PDF/A-2a and PDF/UA-1 at once |
| [`remote_links.exs`](https://github.com/thatsme/tincture/blob/main/examples/remote_links.exs) | A tagged report linking into an appendix in a separate file |
| [`stamp.exs`](https://github.com/thatsme/tincture/blob/main/examples/stamp.exs) | An approval stamp drawn once as a form XObject and placed four times |
| [`telemetry.exs`](https://github.com/thatsme/tincture/blob/main/examples/telemetry.exs) | The telemetry spans, printed as a document is built |

## What it does not do

Stated plainly, because a library's gaps matter as much as its features:

- **It cannot read PDFs.** Write-only: no merging, stamping, filling someone
  else's template, or text extraction.
- **It does not produce or validate invoice XML.** It embeds what it is given,
  and cannot see whether the page and the XML agree.
- **Complex scripts.** Arabic and the Indic scripts need contextual shaping,
  which is not implemented. "Supports Unicode" is not "typesets Arabic".
- **No timestamp authority.** A signature proves a document has not changed,
  not *when* it was signed.
- **No object or cross-reference streams.** Streams are compressed, but every
  object is written uncompressed into a classic cross-reference table, so a
  document of many small objects is larger than it needs to be.
- **Colour is device RGB, grey and CMYK** — no spot colours, no ICC-based
  spaces beyond the PDF/A output intent.

[ROADMAP.md](ROADMAP.md) sets out each of these and roughly in what order.

## Heritage

Tincture is the fourth link in a chain, and none of it started here:

| | | |
|---|---|---|
| **erlguten** | Joe Armstrong | The original Erlang typesetting system, named for Gutenberg. Armstrong designed the typographic model, the box/glue layout approach and the PDF object assembly that Tincture still follows. |
| **[NGerlguten](https://github.com/CarlWright/NGerlguten)** | Carl Wright | The maintained continuation, which carried erlguten forward with font handling and additional layout work. Last released 2013. |
| **[ex_guten](https://github.com/hwatkins/ex_guten)** | Hugh Watkins, MIT, 2026 | The Elixir port Tincture forks from. Its struct-based (non-`gen_server`) architecture, TrueType/OpenType embedding, Knuth-Plass implementation and parity suite against Armstrong's original `eg_test` documents are all retained here. |
| **Tincture** | this repository | Continues the line. |

The git history is intentionally preserved rather than squashed, so Hugh
Watkins' original commits remain attributable in the log. His copyright notice
is retained in [LICENSE](LICENSE), and [NOTICE](NOTICE) records the full chain
along with the provenance of the bundled font metrics and hyphenation data
under `priv/`.

Tincture is an independent continuation. It is not endorsed by, affiliated
with, or maintained by any of the above authors.

## Architecture

Each layer is usable on its own; the one above it is a convenience.

```
┌──────────────────────────────────────────────┐
│ Tincture            drawing, text, links,    │
│                     forms, tagging, signing, │
│                     attachments, e-invoices  │
├──────────────────────────────────────────────┤
│ Tincture.Layout     boxes, tables, templates │
├──────────────────────────────────────────────┤
│ Tincture.Typography hyphenation, line        │
│                     breaking, kerning        │
├──────────────────────────────────────────────┤
│ Tincture.PDF        document state, fonts,   │
│                     serialisation, crypto    │
├──────────────────────────────────────────────┤
│ Tincture.Font       TrueType, OpenType, CFF  │
└──────────────────────────────────────────────┘
```

A document is an immutable struct threaded through a pipeline. Nothing is
written until `export/2`, so a document can be built, inspected and tested
before any bytes exist — with one deliberate exception: a signature covers the
finished file, so `Tincture.PDF.Sign` reserves space, measures the real offsets
and patches the result.

[docs/architecture.md](docs/architecture.md) has the whole picture: the export
pipeline, how attachments and electronic invoices are connected to the
document, and which tool checks what.

### Module mapping (erlguten → Tincture)

Names in plain text are internal — they record where the code came from, not an
API you can call.

| erlguten module | Tincture module | Purpose |
|---|---|---|
| `eg_pdf` | `Tincture.PDF` | Core PDF state |
| `eg_pdf_page` | Tincture.PDF.Page | Page management |
| `eg_pdf_lib` | Tincture.PDF.Ops | Drawing operations |
| `eg_pdf_obj` / `eg_pdf_op` | `Tincture.PDF.Serialize`, `.Object`, `.FontEmbed` | Binary assembly |
| `eg_pdf_image` | Tincture.PDF.Image | Image embedding |
| `eg_font_map` | Tincture.Font | Font registry and metrics |
| `eg_afm` | Tincture.Font.AFM | Adobe Font Metrics parsing |
| `eg_richText` | `Tincture.Typography.RichText` | Rich text representation |
| `eg_line_break` | Tincture.Typography.LineBreak | Line breaking |
| `eg_hyphenate` | `Tincture.Typography.Hyphen` | TeX hyphenation |
| `eg_table` | `Tincture.Layout.Table` | Table layout |
| `eg_block` | `Tincture.Layout.Box` | Text box layout |
| `eg_xml_lite` / `eg_xml2richText` | `Tincture.Layout.Template` | XML templates |

Among the modules with no erlguten ancestor: `Font.Context`,
`Font.UnicodeRanges`, `PDF.Archival`, PDF.Attachment, `PDF.CMS`, `PDF.Encrypt`, PDF.Facturx, `PDF.ICC`,
`PDF.Sign`, `PDF.Structure`, `Telemetry`.

## Design decisions

**Structs over `gen_server`.** erlguten holds PDF state in a process. ex_guten
replaced that with immutable structs and a pipeline API; Tincture keeps it.

**Layered.** Need raw PDF output? Use `Tincture.PDF`. Need typesetting? Use the
top-level API.

**Refuse to lie about the output.** `set_pdf_a/2` writes a conformance claim
into the file, so `export/2` refuses to produce one the document does not meet,
naming every violation. Passing that check is not conformance — Tincture sees
the document it built, not the file a validator sees — which is why the
examples are validated rather than trusted.

## Development

```bash
git clone https://github.com/thatsme/tincture.git
cd tincture
mix deps.get
mix check      # format, warnings-as-errors, Credo, Dialyzer, coverage
mix examples   # rebuild every example PDF
```

Benchmarks and showcase renders live under `scripts/`:

```bash
EX_GUTEN_BENCH_ITERS=500 mix run scripts/benchmark_typography.exs
EX_GUTEN_DOC_BENCH_ITERS=100 mix run scripts/benchmark_document.exs
mix run scripts/render_invoice_showcase.exs tmp/invoice_showcase.pdf
```

## Acknowledgments

- **Joe Armstrong** — original erlguten author and Erlang co-creator
- **Carl Wright** — NGerlguten maintainer, who kept erlguten alive
- **Hugh Watkins** — author of ex_guten, the Elixir port Tincture forks from and
  the source of most of the engine in this repository
- **The TeX community** — hyphenation algorithms and typesetting principles

## License

MIT.
