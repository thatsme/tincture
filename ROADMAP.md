# Roadmap

What Tincture would need to be a defensible choice for enterprise document
generation, and roughly in what order.

Nothing here is assumed. Where something is missing it was checked against the
source. Where a conformance item is claimed done, the document that exercises
it passes a validator in CI; where a feature is claimed done, it has tests.
Which constructs the validated documents do not exercise is listed in the
[README](README.md#what-the-validated-documents-actually-exercise).
Partial support is said to be partial, because "we have forms" and "we have the
forms you need" are different claims.

## At a glance

**Done, and checked by an independent tool** (except telemetry, which is
covered by the test suite only)

| | |
|---|---|
| Accessibility — PDF/UA-1 | passes veraPDF 1.30.2 (PDF/UA-1 profile) in CI on every commit; at 0.5.12: 106 of 106 rules on each of ten documents, three of them forms. Every testable fault of the Matterhorn Protocol is tried in CI ([what that shows](README.md#what-106-of-106-means)). On a corpus that exercises 20 of 38 structure types ([1](#1-accessibility--tagged-pdf-pdfua), [coverage](README.md#what-the-validated-documents-actually-exercise)) |
| Archival — PDF/A-2b, 2u, 2a | passes veraPDF 1.30.2 in CI on every commit; at 0.5.12: up to 153 of 153 rules, on three documents: a report, a form and a signed document ([2](#2-archival--pdfa)) |
| Digital signatures | SHA-256, SHA-384 and SHA-512 verified by an independent verifier in the test suite; `signed.pdf` and `signed_archival.pdf` pass `openssl cms -verify` in CI on every commit, for integrity only, since their certificates are self-signed ([3](#3-digital-signatures)) |
| Forms | every field type with its own appearance, embedded fonts in fields, tagged and archival forms; validated by veraPDF at PDF/UA-1 and PDF/A-2a, 2b and 2u in CI ([6](#6-forms-completed)) |
| Electronic invoices — Factur-X (ZUGFeRD) | `facturx.pdf` passes veraPDF 1.30.2 at PDF/A-3a, 3b and 3u and at PDF/UA-1, and Mustang 2.27.0, in CI on every commit. Attaching XML the caller supplies; producing or validating it is not covered ([guide](docs/guides/electronic-invoices.md), [design](https://github.com/thatsme/tincture/blob/main/docs/design/facturx.md)) |
| Telemetry | covered by the test suite; no independent tool applies ([9](#9-operability)) |

**Planned releases**

| | |
|---|---|
| 0.6.0 | **Signatures for Europe.** The PAdES signature format, and incremental updates, so that a document can carry more than one signature ([3](#3-digital-signatures)). An unknown option raises everywhere, as 0.5.0's warning says |

This is the order of work, with no dates promised. Electronic invoices were
0.5.0's subject, and nothing below was left out of them. Known defects come
before other work, and thirteen releases have been for them.
0.5.1: text in an OpenType font, and characters above U+FFFF in a TrueType
font, are drawn with the right glyphs, on the page and in form fields.
0.5.2: a TrueType subset holds every glyph the text draws, a character with a
variation selector is drawn as the variant, and a form field's text is placed by
its font's line height
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.2-subsets-and-field-lines.md)).
0.5.3: long text is laid out in time that grows with its length
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.3-layout-time.md)).
0.5.4: words are hyphenated in the right places, for code that calls the
hyphenation itself
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.4-hyphenation.md)).
0.5.5: a line does not end inside a word that changes style
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.5-words-of-two-styles.md)).
0.5.6: justified text with `line_break: :optimal` is broken by how far its spaces
stretch, which by default it was not
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.6-optimal-justified.md)),
and paragraphs can be hyphenated
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.6-hyphenated-paragraphs.md)).
0.5.7: a rotated paragraph is turned as a whole
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.7-rotated-paragraphs.md)).
0.5.8: ten corrections in text boxes, page templates and tables
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.8-boxes-templates-tables.md)).
0.5.9: large tables and text in embedded fonts take a fraction of the time, with the
same output
([design](https://github.com/thatsme/tincture/blob/main/docs/design/lookup-and-table-time.md)).
0.5.10: a long document is exported in a third less time, and usually with less memory,
with the same output
([design](https://github.com/thatsme/tincture/blob/main/docs/design/export-memory.md)).
0.5.11: text in the standard fonts is right with every character they have, such as "ä"
and "€", and not only in ASCII
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.11-standard-font-text.md)).
For 0.6.0 it leaves one change: with fallback fonts, "€" is still drawn in the fallback font
although Helvetica has it.
0.5.12: text is as wide on the page as it was measured, so right-aligned amounts stand under
each other and lines stay inside their margin
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.12-measured-width.md)).
0.5.13: a paragraph with fallback fonts or ligatures is measured as it is drawn, so Greek
in Helvetica with a fallback font breaks into lines and no longer runs off the page
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.13-fallback-and-ligature-widths.md)).

**Everything else, roughly in order**

1. ~~**Transparency and shading**~~ — **done.** Constant alpha and axial and
   radial gradients. See [5](#5-transparency-and-shading); blend modes and
   patterns remain.
2. ~~**Accessibility completed**~~ — **done.** Tagging for `Layout.Template`
   and `Layout.Box`, `/Tabs /S`, and checks beyond veraPDF. See
   [1](#1-accessibility--tagged-pdf-pdfua) for what they found and what
   remains.
3. ~~**Forms completed**~~ — **done** in 0.4.0. Every field type carries its
   own appearance stream, signature widgets included, so a signed document
   can also be PDF/A; fields may use embedded fonts; archival documents may
   carry form fields; and in a tagged document each widget is owned by a
   `Form` element. All validated: `archival_form.pdf` and
   `signed_archival.pdf` at PDF/A-2a, 2b and 2u and at PDF/UA-1, and
   `tagged_form.pdf` at PDF/UA-1. See [6](#6-forms-completed).

   It was worth more than its own entry. An `/AP` stream is a form XObject: a
   nested content stream with its own resources, holding text laid out and
   clipped. Form XObjects are now a public primitive (`form_xobject/5`), and
   they are what patterns and soft masks on drawn content need, so items 5
   and 6 are substantially cheaper now.
4. **File size and the file's byte layout**, in three parts:
   - ~~**4a. Stream compression**~~ — **done** in 0.5.0. Every stream but the
     XMP metadata is Flate-compressed. See
     [8](#8-file-size-and-streaming).
   - **4b. Object and cross-reference streams** — file size, for a document
     of many small objects.
   - **4c. Incremental updates** — what a second signature, or any later
     stamping, depends on. Planned for 0.6.0.

   4b and 4c are grouped because both rewrite the file's byte layout and both
   collide with signing.
5. **Colour beyond RGB, and patterns** — spot inks and ICC spaces for print
   production, plus a gradient as the fill of an arbitrary path. Both
   prerequisites are then in place: `/ExtGState` gives overprint a home, and
   item 3 gives patterns their XObject.
6. **Signature timestamping** — proof of *when*. Ships as `tincture_tsa`, since
   it needs an HTTP client. Item 3 gave it the signature appearance a
   PAdES-over-PDF/A document cannot do without.
7. **Complex scripts** — the largest effort, and the narrowest audience unless
   you are targeting those markets.
8. **Reading PDFs** — a sibling library. See [10](#10-reading-pdfs).

Smaller items for the next releases: hyphenation patterns for more languages,
German, French and Italian among them, from files whose licence allows it; XFDF as a `:submit` format, which would
carry Unicode values safely; signing an encrypted document, which `sign/3`
and `encrypt/2` refuse to combine since 0.4.0 (see [3](#3-digital-signatures)).
`Tincture.Font.UnicodeRanges` has had no caller in the library since 0.4.0,
which refuses fonts without a readable character map; it stays public API
until 1.0.

The ordering is risk-ascending by design: additive work first, the byte layout
of the serialiser last. Where an item makes a later one cheaper, that is said
rather than left to be rediscovered.

## Where it stands today

Solid: text and vector drawing with alpha and gradients, TrueType/OpenType
embedding with subsetting on
by default, the typography engine (Knuth-Plass line breaking, TeX hyphenation patterns,
GPOS kerning, GSUB ligatures), page templates with pagination, tables, JPEG and
PNG images with alpha, interactive forms with every field type, AES-256
encryption, tagged PDF for accessibility, PDF/A archival output, file
attachments, Factur-X electronic invoices, digital signatures, links within and between documents, telemetry. No required runtime
dependencies. At 0.5.12: 2,240 tests; coverage: CI fails below 80%, and
measured 93.3% in CI at 0.5.12;
Credo `--strict` clean with pre-existing findings in `lib/` exempted inline one
by one and `test/` and `scripts/` exempt from the structural checks, clean
Dialyzer, CI on four Elixir versions.

That covers invoices, statements, reports, letters and contracts — documents a
person reads, keeps, and has to be able to rely on. What follows is what it does
not yet cover.

---

## How this is packaged

**The split rule is dependency footprint, not feature size.** Anything that
would drag a new dependency into the core goes in a satellite package. Anything
pure stays here.

The core — object model, fonts, typography, layout — has zero dependencies, and
that is the promise rather than an accident of the current feature set. It is
also what makes a feature request answerable: "not in core, that would be a
separate package" is an architectural answer, not a refusal. The core stays
small by construction, not by discipline.

| | Needs | Where |
|---|---|---|
| **`tincture`** | nothing | core, forever |
| `tincture_svg` | an XML parser (saxy) | satellite |
| `tincture_markdown` | earmark | satellite |
| `tincture_tsa` | an HTTP client, for RFC 3161 | satellite |
| `tincture_phoenix` | Plug, for `send_pdf/3` and controller helpers | satellite |

`tincture_tsa` is the case that shows why the rule earns its keep: PAdES
long-term validation needs a timestamp authority, and without the split the core
would grow a Finch or a Req to support it. Compression is the mirror image and
stays in core — `:zlib` is OTP, so it costs nothing.

**Do not create satellites speculatively.** Each one appears when its first real
dependency does, and not before. The cost is honest: N packages instead of one,
each carrying a compatibility range against the core. That is a real job, not a
formality.

For a borderline case there is a cheaper middle — an optional dependency with a
`Code.ensure_loaded?/1` guard, which is how `:telemetry` is already carried. One
package, no version matrix, at the price of compile-time conditionals and a
`mix.exs` listing things most users will not install. Fine for one or two
integrations, ugly at five.

### The extension point is the actual work

Satellites must be buildable on the public API. If one needs a private function,
the core has to be bumped for every satellite — which is the version matrix with
none of the benefit, and it is a difficult thing to walk back once published.

The instinct is to define a behaviour for this. It is the wrong instinct, and
worth writing down why, because it will recur.

A behaviour exists so the core can dispatch into code it does not know about.
Every satellite on the list above is a **caller**, not an implementer:

```elixir
Tincture.SVG.place(pdf, svg, x, y)   # takes a document, calls public API,
                                     # returns a document
```

Tincture never invokes it. Nothing dispatches. A `@callback draw/3` would
therefore describe a relationship that does not exist — and its second argument
could only be `term()`, which is the tell: a placeholder with a typespec on it
rather than a design.

A behaviour is right for the *reverse* direction, where the core calls out and a
package implements: an image codec registry so someone can add WebP, a font
source, an ICC profile provider. None of the planned satellites are that. When
one is, define it then.

So the real obligation is narrower and more useful: **the public API has to be
sufficient to build a satellite against.** The way to find out is to build one:

> Write `tincture_svg` as a spike on a branch, against the public API only, and
> do not publish it. If it reaches for a private function, that names exactly
> which seam to cut and what shape it should be. If it does not, the answer was
> "no extension point needed", learned for free.

Publishing a guessed behaviour costs more than that spike, because it invites
someone to implement the wrong thing. Marking one "experimental" does not help:
that reads as binding to everyone except its author.

Two things already bear on this. `Layout.Template.parse_xml/1` uses `:xmerl`,
which is OTP — so XML in core costs nothing, and `tincture_svg` is a judgement
about wanting a streaming parser rather than a dependency the rule forces out.
And the Markdown showcase (`lib/tincture/showcase/markdown_doc.ex`) hand-rolls a
small regex markdown parser; it is `@moduledoc false`, so it commits to nothing
publicly, and it should stay that way — that parser is the seed of
`tincture_markdown`, not of a core API.

---

<a id="1-accessibility--tagged-pdf-pdfua"></a>

## 1. Accessibility — tagged PDF (PDF/UA)

**Status:** `examples/output/accessible.pdf` passes veraPDF 1.30.2 (PDF/UA-1
profile) in CI on every commit; at 0.5.12: 106 of 106 rules, 1686 of 1686
checks. The other nine PDF/UA examples pass it too.

Reproduce it with:

    verapdf --flavour ua1 examples/output/accessible.pdf

Compliance belongs to a *document*, not a library: Tincture gives you the tools
to produce a conforming file, and whether yours conforms depends on how you tag
it. What validation establishes is narrower: for the constructs the validated
documents emit, correct usage is not blocked by a defect in the output. It
found three such defects. It says nothing about constructs those documents do
not emit. Form fields in tagged documents joined the corpus with
`tagged_form.pdf` and `archival_form.pdf` (below).

`Tincture.tag/4` produces the structure tree, marked content around the
operators that draw each element, the parent tree linking them, `/MarkInfo`,
`/Lang`, alternative text and `/Scope` on header cells. That is the layer a
screen reader reads, and it is what Section 508, EN 301 549 and equivalent
rules are asking for.

- ~~**Tagging the remaining layout helpers.**~~ **Done.** `Layout.Box` tags
  flowed text, `Layout.Template` marks its header and footer as artifacts, and
  `Layout.Table` already emitted its own structure. All three take `:tag`,
  defaulting to `:auto` — they mark up only when the caller is already tagging,
  since a tree holding one element and nothing else reads worse than none.
- ~~`/Tabs /S` on pages.~~ **Done**, on tagged pages: tab order follows the
  structure tree rather than the order annotations happen to have been added
  in. Untagged pages do not carry it, having no structure to follow.
- ~~**Automatic alt text prompting.**~~ **Done**, and stronger than prompting.
  A `:figure` without `:alt` is a violation, `Tincture.pdf_ua_violations/1`
  lists them, and `export/2` refuses — the same treatment a false PDF/A claim
  gets, for the same reason. A reader that finds a figure it cannot describe is
  worse off than one that finds no tag at all. `enforce: false` still escapes.

- ~~**Link annotations reachable from the structure tree.**~~ **Done.** A
  `/Link` element now references its annotation through `/OBJR`, the annotation
  carries `/StructParent`, and `/ParentTree` resolves both. Every tagged
  document before 0.3.0 was missing this.
- ~~**Link alternative text.**~~ **Done.** `:contents` on `link/7` and
  `text_link/6`, required in a tagged document, with no default. veraPDF's rule
  (PDF/UA-1 7.18.5-2) checks only that a description is present, so one
  generated from the link text would pass it and help nobody.

What remains:

- ~~**The corpus audit.**~~ **Done**, and it found two more defects. 20 of 38
  structure types are exercised by the validated documents; the other 18 have
  never been through a validator. The README lists them, and a test fails when
  the set drifts. Closing the gap is ongoing work — the audit was the part that
  had never been done.
- ~~**`:note` has no `/ID`, and fails clause 7.9.**~~ **Done** in 0.3.1. The
  identifier is generated and resolves through a new `/IDTree` on the structure
  tree root. No rule in any of veraPDF 1.30.2's profiles mentions `/IDTree`, so
  no validator run checks it; the test suite does. An `/ID` with no tree is
  unusable rather than merely unverified.
- ~~**Form fields cannot be made PDF/UA conformant.**~~ **Done** in 0.4.0.
  Clause 7.18.4 requires a widget annotation to be nested in a `Form`
  structure element. Each widget of a field created inside a `tag/4` scope is
  owned by a `Form` element of its own, through the `/OBJR` machinery links
  use, with `/StructParent` and the parent tree the other way; export refuses
  a field outside every scope, and one with no `:tooltip`. `tagged_form.pdf`
  and `archival_form.pdf` carry every field type into the validated corpus,
  and a CI step traces each widget's ownership in their bytes.
- ~~**Checks beyond veraPDF.**~~ **Done.** In 2026, before 0.5.0, the PDF/UA
  examples were audited by hand with PAC 2026.1, a Windows application with no
  command line: on 2026-10-19, 2026-11-05 and 2026-11-10. The first audits found
  what veraPDF had passed:

  - a painting operator with no path to paint, which viewers ignore;
  - tagged figures with no bounding box (`/BBox`);
  - inline elements — links, notes, figures — placed directly in a section or
    the document with no `/Placement /Block`;
  - headings and no outline to navigate them by;
  - and, in following up, a tag left open across a page change.

  All were fixed in 0.3.4. Those audits describe the files of their day and
  make no claim about today's. Since 0.5.0 `scripts/ua_check.py` looks for the
  same defects, and for text contrast, on every commit, and
  `scripts/matterhorn_check.sh` proves that each testable condition of the
  Matterhorn Protocol is noticed here.
- **The footnote in `compliant.pdf`.** Its `Note` is not referenced by a
  `Link`, and contains no `Lbl`. Both are best practice for footnotes rather
  than PDF/UA-1 requirements, and are a known gap.
- **A tag left open across a page change.** Calling `add_page/1` or
  `set_page/2` while a content tag or an `artifact/2` block is open would write
  a marked-content sequence that begins on one page and ends on another, which
  a content stream cannot hold. It warned from 0.3.4. In 0.4.0 it raises
  `ArgumentError`, naming what is open, because marked content cannot span
  content streams. A figure cannot span pages, since `:figure` is a content
  tag: changing page while it is open raises. A figure that draws nothing
  raises `ArgumentError` when it closes, unless it is given `:bbox`.
- **More of what a library can see.** Figure bounding boxes and the placement
  of inline elements at block level are now written automatically, so neither
  is left to the caller. Three rules are checked as violations: a `:figure`
  without `:alt`, a link outside a `:link` element, and a link with no
  `/Contents`. 0.4.0 adds four: a form field with no `:tooltip`, a form
  field outside every `tag/4` scope, and a tagged document with no language
  or no title. Heading-level order and table header association are the
  candidates left; whether an alternative text is *accurate* is not one a
  library can settle.

<a id="2-archival--pdfa"></a>

## 2. Archival — PDF/A

**Status:** `examples/output/archival.pdf` passes veraPDF 1.30.2 in CI on
every commit; at 0.5.12: PDF/A-2b (144 of 144 rules, 3488 of 3488 checks), PDF/A-2u
(146 of 146 rules, 4170 of 4170 checks) and **PDF/A-2a** (153 of 153 rules,
4514 of 4514 checks) — and the PDF/UA-1 profile at the same time (106 of 106
rules, 2496 of 2496 checks), since 2a is the accessible archival level and
subsumes the tagging requirement.

    verapdf --flavour 2a  examples/output/archival.pdf
    verapdf --flavour ua1 examples/output/archival.pdf

Two more documents pass the same four profiles in CI: `archival_form.pdf`,
an interactive form, and `signed_archival.pdf`, a signed document. Their
counts are in [examples/README.md](examples/README.md).

`Tincture.set_pdf_a/2` adds what archival validity needs: an sRGB output
intent, XMP carrying the conformance claim, and a file identifier. The ICC
profile is built by `Tincture.PDF.ICC` from published sRGB constants rather
than read from the system or shipped from elsewhere, so a document is
reproducible on any machine.

Output is deterministic: the file identifier is derived from the content and
the profile carries no creation date, so an archived file can be checked
against a rebuild.

What remains:

- ~~**Enforcement.**~~ **Done.** `export/2` refuses to write a conformance
  claim into a document that breaks one, naming every violation. See
  `Tincture.PDF.Archival`. It remains a partial check by construction —
  Tincture sees the document it built, not the file a validator sees — so
  passing it means "nothing Tincture knows of is wrong", not "this is PDF/A".
- **PDF/A-1.** Part 1 is stricter than part 2. It requires an accurate
  `/CIDSet` for every subset CIDFont (veraPDF 1.30.2, PDFA-1B 6.3.5-3), which
  Tincture deliberately does not emit: the glyphs a subset keeps are not
  tracked as CIDs, so an accurate one cannot be produced yet. Part 2 makes
  `/CIDSet` optional and rejects only an inaccurate one
  (PDFA-2B 6.2.11.4.2-2), which is why omitting it is right there. See the
  0.1.0 entry in [CHANGELOG.md](CHANGELOG.md). Part 1 also forbids
  transparency.
- **A form filled in and saved by a viewer.** PDF/A describes the file
  Tincture writes, not the file after a viewer has filled it in. A viewer
  that saves a filled form may remove the PDF/A identification and add
  objects of its own. Measured on 2026-11-02, on `archival_form.pdf` as it
  was then (PDF/A-2u, untagged), filled in and saved with Save As in Acrobat
  Reader 2026.002.22031: Reader kept Tincture's bytes and
  appended its changes, and the saved file fails veraPDF 1.30.2 at 2b and 2u
  on one rule, 6.6.4-1, because the metadata Reader rewrote has no PDF/A
  identification. Reader also added two whole copies of the field font and
  two fonts it did not embed. Tincture cannot prevent either.
- **CMYK output intents.** The built-in intent is sRGB. Print production
  targeting a CMYK condition needs its own profile, which means accepting one
  from the caller.

## 3. Digital signatures

**Status: done.** `Tincture.sign/3` produces a detached PKCS#7 signature
covering the whole file, in a `/ByteRange` a verifier can reproduce.

Two checks, neither sharing code with the signer:

- the test suite verifies SHA-256, SHA-384 and SHA-512 signatures with an
  independent verifier, and checks that altering the document breaks each;
- CI verifies `examples/output/signed.pdf` and
  `examples/output/signed_archival.pdf` with `openssl cms -verify` on every
  commit, and checks that a tampered copy of each fails. The examples'
  certificates are self-signed, so this checks the signature's integrity, not
  chain trust.

The CI check runs:

    elixir scripts/extract_signature.exs examples/output/signed.pdf tmp/sig
    openssl cms -verify -binary -inform DER -in tmp/sig/signature.der \
      -content tmp/sig/content.bin -noverify -out /dev/null

OTP ships no CMS encoder, so `Tincture.PDF.CMS` builds the `SignedData`
structure in DER directly — still no third-party dependencies, since `:crypto`
and `:public_key` are OTP applications.

Signing breaks the pure-transformation model that holds everywhere else:
a signature covers the finished bytes including where objects landed, so
`export/2` reserves space, measures the real offsets, signs, and patches the
result back without moving anything. See `Tincture.PDF.Sign`.

What remains:

- **Timestamps (RFC 3161).** A signature proves the document has not changed,
  and who signed it as far as the certificate is trusted. It does not prove
  *when*: the time is the signing machine's own claim. Long-term validation
  (PAdES B-LT, B-LTA) needs a timestamp authority, which means an HTTP client —
  so this lands as `tincture_tsa` rather than in the core. See
  [How this is packaged](#how-this-is-packaged). What the core owes it is an
  extension point good enough to build on without reaching for internals.
- **Incremental updates**, planned for 0.6.0, without which a document can carry only one
  signature and cannot be counter-signed or amended after signing.
- ~~**Signed archival documents.**~~ **Done** in 0.4.0. A visible signature
  field carries its own appearance, empty or with a `:label`, and an
  invisible one has a zero rectangle, so the PDF/A check accepts a signature
  field. `examples/output/signed_archival.pdf` is signed, PDF/A-2a and
  PDF/UA-1, and passes veraPDF in CI, including PDF/A-2's three signature
  rules (ISO 19005-2 clause 6.4.3). Long-term validation (PAdES B-LT) needs
  the timestamps above.
- **Signing an encrypted document.** `sign/3` and `encrypt/2` refuse to be
  combined, naming the combination. The combination never produced a file in
  any release.
- **PAdES subfilters**, planned for 0.6.0. `/adbe.pkcs7.detached` is the widely supported form;
  `/ETSI.CAdES.detached` is what the European regulation names.

## 4. Colour beyond RGB

**Status: `:device_gray`, `:device_rgb` and `:device_cmyk` only.** No
`/Separation`, no `/DeviceN`, no ICC-based spaces.

Print production needs spot colours and calibrated colour. A brand colour that
must match across a print run cannot be expressed as device CMYK.

Needs: `/Separation` for spot inks, `/DeviceN` for multi-ink, `ICCBased` for
calibrated spaces, and an overprint control (`/ExtGState`, item 5).

## 5. Transparency and shading

**Status: done for alpha and gradients.** `Tincture.set_alpha/2` emits
`/ExtGState` with `/ca` and `/CA`; `linear_gradient/7` and `radial_gradient/7`
emit shading types 2 and 3, with any number of stops.

Both are written inline into the page resource dictionary rather than as
indirect objects, so adding a gradient renumbers nothing and leaves a document
that uses none byte-identical.

What remains:

- **Blend modes.** `/BM` is not set, so everything composites normally.
- **Patterns.** No `/Pattern`, so a gradient cannot yet be used as the fill of
  an arbitrary path — only of a rectangle.
- **Soft masks on drawn content.** `/SMask` still applies to images only.

## 6. Forms, completed

**Status: done in 0.4.0.** The field set is complete, every field has its
appearance, fields may use embedded fonts, and forms can be tagged and
archival. Text, checkbox, choice, radio group, push button and signature
fields all exist, with reset, URL and submit actions. `tagged_form.pdf`
passes veraPDF's PDF/UA-1 profile in CI with every field type, and
`archival_form.pdf` and `signed_archival.pdf` pass PDF/A-2a, 2b and 2u and
PDF/UA-1.

In a tagged document, each widget of a field created inside a `tag/4` scope
is owned by a `Form` structure element (ISO 14289-1 clause 7.18.4), and
`export/2` refuses a field without a `:tooltip` or outside every scope. In a
document that declares PDF/A, text, choice and signature fields are allowed,
each carrying its own appearance; a field that draws text must use an
embedded font, and push buttons are refused, since PDF/A forbids a widget's
action.

Every field carries a generated `/AP` appearance stream, so it renders
anywhere — printing, thumbnails, server-side rasterising — not only in an
interactive viewer. Text and choice values are laid out and clipped by
Tincture: single-line, wrapped multiline, aligned with `:align`, and list boxes
scrolled to their selection. `/NeedAppearances` is not written. A visible
signature field's appearance is empty, or draws one line of `:label` text; an
invisible signature field (`invisible: true`) has a zero rectangle and no
appearance. A signature field written by Tincture has been signed later by
PDFgear 2.1.16, as an incremental update that left Tincture's bytes unchanged;
whether a signing tool keeps or replaces a `:label` has not been observed.

Limitations that sit in the viewer, each stated on the function it concerns:

- when someone types characters a field's font cannot encode, PDFium (Chrome,
  Edge) adds a font of its own, unembedded, even when the field's embedded
  font has the characters. pdf.js uses the field's font;
- Acrobat Reader draws typed text in its own Myriad Pro, whatever embedded font
  the field has, and a character Myriad Pro lacks as a crossed box; the value
  it saves is right;
- in Acrobat Reader, a dropdown whose options use characters outside WinAnsi
  shows them garbled while the list is open, and a newly selected option
  garbled until the document is saved; the stored value is correct;
- in Acrobat Reader, the field highlight covers an unsigned signature field
  on screen; its `:label` shows in print;
- a viewer that saves a filled form may remove the PDF/A identification and
  add objects of its own ([2](#2-archival--pdfa)).

Next for forms: XFDF as a `:submit` format, which would carry Unicode values
safely.

Also missing: JavaScript actions for client-side validation, and per-field
appearance customisation (border and background colours). A bordered text or
choice field declares its border, in the black its appearance draws it in, as
`/MK /BC` and `/BS /W`; a push button declares its face, frame and caption, as
`/MK /BG`, `/MK /BC` with `/BS /W`, and `/MK /CA`. Nothing else from `/MK` is
written.

Text and choice fields may use a TrueType or OpenType font registered with
`register_ttf_font/4` or `register_otf_font/4`. It is written as a `Type0` font
with Identity-H encoding, and page text in the same font shares one font
dictionary and one font program. A field someone can type into needs the whole
font embedded, with `full_font: true` or a font registered with
`subset: :none`, and a font whose licence (OS/2 `fsType`) allows editable
embedding. A push button's caption and a signature field's label may use a
registered font too, subset to their characters, since neither is editable.
Checkboxes and radio buttons, which draw no text, use the standard 14 fonts.

## 7. Complex scripts

**Status: `bidi: :basic` and GSUB ligature substitution only.**

Arabic and the Indic scripts need contextual shaping — glyph selection that
depends on neighbouring characters — plus mark positioning and cursive
attachment. That means implementing the relevant parts of GSUB (types 5–8) and
GPOS (types 3–6), which is a significant body of work and the reason HarfBuzz
exists.

Vertical writing for CJK is a separate gap: no `/WMode`, no vertical metrics
from `vhea`/`vmtx`.

Worth being honest that this is the largest single item on the list, and that
"supports Unicode" is not the same as "typesets Arabic correctly".

## 8. File size and streaming

**Status: partial.** Streams are compressed since 0.5.0. No object streams,
no cross-reference streams, no linearisation.

Every object is written into a classic xref table. Since 0.5.0 every stream
is Flate-compressed (`:zlib.compress/1`, level 6) except the XMP metadata,
which stays unfiltered so that tools which do not read PDF can still find it
(ISO 32000-1 14.3.2). JPEG data is embedded as it is, DCT-encoded; a PNG
image's data and soft mask, and a CIDToGIDMap, were Flate-compressed before
0.5.0 and are unchanged. On the committed examples a file is 38%–53% of its
uncompressed size, 44% over all seventeen. `compress: false` on `export/2`
and `save/3` writes the streams as 0.4.2 did, byte for byte, except in a
tagged document whose `Layout.Template` draws a header or a footer, which is
now marked as one.

Object streams and xref streams (PDF 1.5, 2001) would meaningfully shrink
documents with many small objects. Linearisation ("fast web view") lets a viewer
render page one before the whole file arrives, which matters when documents are
served over HTTP.

All of this stays in core: `:zlib` ships with OTP, so compression costs no
dependency.

Separately, `export/1` builds the entire document in memory. A streaming
export would bound memory for large documents — a thousand-page statement run
currently holds everything at once. Measured at 0.5.10, with pages of 400
words in one embedded font, on one machine with OTP 27:

| | 100 pages | 1,000 pages |
|---|---|---|
| Peak that export adds | 32 MB | 160 MB |
| Export | 0.19 s | 2.12 s |
| The file | 0.5 MB | 5.1 MB |

The peak depends on the document and the OTP version: on OTP 28, 1,000 pages added
142 MB. An earlier measurement, on another machine with OTP 28, looked
at the document itself: before export it took 6.6 MB at 100 pages, 59 MB at 1,000 and
583 MB at 10,000. Exporting the 10,000 pages, in one run, took 18 s and added 1.4 GB,
because the garbage collector goes through the whole document again and again. It is the
document that takes the memory, about 59 KB a page against 5 KB in the file, so a
streaming export has to let go of finished pages. It **waits for someone who needs it**.
What was tried without it is in
[the design](https://github.com/thatsme/tincture/blob/main/docs/design/export-memory.md),
and an earlier measurement, of longer pages, in [9](#9-operability).

## 9. Operability

- ~~**Telemetry.**~~ **Done.** Three spans — document, page and font embed —
  with duration, byte sizes and document shape. `:telemetry` is optional, so
  the zero-required-dependency claim still holds. See `Tincture.Telemetry`.
- ~~**Links between documents.**~~ **Done** in 0.3.2, closing
  [#1](https://github.com/thatsme/tincture/issues/1). `{:file, path}` and
  `{:file, path, page}` emit a `/GoToR` action resolved relative to the
  document carrying the link, so a set of files that ship together can refer
  to each other. Named destinations are reserved and unimplemented; the page
  index is a promise about a file Tincture never reads, which is the
  limitation to know. Viewer behaviour was observed by hand, not checked in
  CI: at 0.3.2, browser-embedded viewers did not follow these links, and at
  0.3.3 neither did macOS Preview, the default PDF viewer on macOS, which on
  macOS 26.6.2 showed a permission alert and did not open the target. A set of
  documents that relies on these links needs a desktop reader that follows
  them; SumatraPDF is the one observed.
- ~~**Memory profile.**~~ **Measured**, in 0.4.0 and again with
  compression, for the streaming export in [8](#8-file-size-and-streaming).
  - **The document:** A4 pages built with `Layout.Template`, one
    `render/4` call per page, with a header and a footer in an embedded sans
    and about 945 words of 11 pt body text a page in an embedded serif,
    generated from a fixed seed so every run builds the same file.
  - **The measurement:** the export runs in one process. A sampler wakes
    every 1 ms and records the whole VM's `:erlang.memory(:total)`; the
    export peak is its maximum less the total just before the export. The
    file and its large streams are off-heap binaries, which a process's own
    heap figure would miss. Sampling can miss a peak shorter than 1 ms, so
    the peak is a lower bound.
  - **The runs:** three of each, each in a fresh VM, on one Windows 11
    machine with Erlang/OTP 27 and Elixir 1.19.5 (not CI's figures).

  | | 0.4.0, uncompressed | 0.5.0, compressed |
  |---|---|---|
  | 100 pages: file size | 4,966,547 bytes | 1,029,957 bytes |
  | 100 pages: export time | 1.67–3.83 s | 1.55–1.76 s |
  | 100 pages: export peak | 116–119 MB | 108–112 MB |
  | 1,000 pages: file size | 47,484,751 bytes | 9,473,532 bytes |
  | 1,000 pages: export time | 43.8–47.2 s | 48.3–49.8 s |
  | 1,000 pages: export peak | 793–993 MB | 936 MB |

  The sizes are exact, the same bytes in every run. The export time varies
  most at 100 pages, where one garbage collection is a large part of the
  run, and the 1,000-page peak by ±11% in 0.4.0, with when the VM releases
  garbage. Compression makes the file a fifth of the size and costs 5–10%
  in export time at 1,000 pages, none measurable at 100. It does not reduce
  the peak: a 1,000-page export still adds about 0.9 GB to the VM, which is
  what a streaming export has to bound.
- **Layout time on long text, since 0.5.3.** Through 0.5.2 the time to lay
  out text grew faster than the text. The causes and the changes are in
  [the design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.3-layout-time.md). On one machine:

  | | Before | 0.5.3 |
  |---|---|---|
  | `Layout.Template.render_document/4`, 8,000 words in Times-Roman | over 20 s (0.5.2) | 0.3 s |
  | a paragraph of 2,000 words, `line_break: :optimal` | 8 s (0.5.2) | 0.2 s |
  | 1,000 pages, one `render/4` call each, embedded font | 337–342 s (0.4.0) | 69 s |

  CI checks that twice the text does not take three times the work or the
  memory, in each function that lays out text, and the same for the rows of a
  table and for text in a font with many glyphs. Tables and such fonts were
  corrected in 0.5.9
  ([design](https://github.com/thatsme/tincture/blob/main/docs/design/lookup-and-table-time.md)).
- **Known limits: page results and tables.** `render_document/4` returns, for
  every page, all the text after it, so its memory grows with the square of
  the page count; a document of many hundreds of pages is better built page by
  page. The cells of `Layout.Table.render/6` do not wrap, and a table does not
  continue on the next page.

## 10. Reading PDFs

**Status: absent — Tincture is write-only.**

Merging documents, stamping an existing file, filling a form template someone
else produced, extracting text: all common enterprise needs, none possible.

A separate library, though not for the usual reason: reading needs no new
dependency, so the split rule does not force it out. It is a different problem —
parsing arbitrary files someone else produced, defensively — and pulling it into
the core would double the surface a writer has to keep correct.

Listed because evaluators will ask, and "no" is a better answer than silence.

---

## A note on the checked items

Compliance belongs to a *document*, not a library. Tincture provides the tools
to produce a conforming file; whether yours conforms depends on how you use
them. What validation established is narrower and more useful: that correct
usage is not blocked by a defect in the output.

It was worth doing. Running veraPDF and OpenSSL against the examples found five
real defects that 1,200 tests had not — among them every content stream
declaring a `/Length` one byte too large, and table header `/Scope` written
where no reader would look for it. Each is recorded in
[CHANGELOG.md](CHANGELOG.md).

Two of those were things that looked like constraints and turned out to be bugs:
links appeared to be forbidden in archival documents, and checkboxes likewise,
until it emerged that Tincture was omitting an annotation flag in one case and
over-setting `/NeedAppearances` in the other. A rule that bans working features
is a bug in the rule.

## Contributing

Any of these is a reasonable place to start, and the ones with a clear
specification, such as object streams, are the most tractable without deep PDF
background. Open an issue before starting something large so
we can agree the shape.
