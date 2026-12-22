# Electronic invoices: Factur-X and ZUGFeRD

Factur-X, called ZUGFeRD in Germany, is one invoice in two forms in one file:
a PDF page a person reads, and the same invoice as XML that accounting
software reads, embedded in it. The container is PDF/A-3, the archival format
that allows attachments.

Tincture draws the page, embeds the XML as the standard requires, and writes
the metadata that announces it. The XML itself comes from the application.

```mermaid
flowchart LR
    D["Invoice data"] --> X["Invoice XML<br/>(CII syntax)"]
    D --> P["Page, drawn with Tincture"]
    X --> A["attach_facturx/3"]
    P --> A
    A --> E["export/2<br/>refuses anything but PDF/A-3"]
    E --> V["Validators:<br/>veraPDF and Mustang"]
```

| Tincture does | The application does |
|---|---|
| draws the page, tagged for accessibility | produces the XML, in the UN/CEFACT Cross Industry Invoice (CII) syntax |
| embeds the XML byte for byte, under the name the standard gives it | makes the page and the XML say the same |
| reads the profile from the XML, and repeats it in the metadata | chooses the profile its recipient accepts |
| refuses a file that is not PDF/A-3 | validates the finished invoice, and sends it |

Factur-X 1.10 and ZUGFeRD 2.6 are the same standard, and the version
implemented.

## A complete invoice

`invoice.xml` is the invoice in CII syntax, and `Body.ttf` a TrueType font:
PDF/A requires every font to be embedded.

```elixir
xml = File.read!("invoice.xml")

Tincture.new()
|> Tincture.page_size(:a4)
|> Tincture.set_metadata(title: "Invoice 2026-0418", author: "Northgate Instruments GmbH")
|> Tincture.set_language("en-GB")
|> Tincture.set_pdf_a(:a3a)
|> Tincture.register_ttf_font("Body", "Body.ttf")
|> Tincture.tag(:document, fn pdf ->
  pdf
  |> Tincture.tag(:h1, fn pdf ->
    pdf
    |> Tincture.set_font("Body", 20)
    |> Tincture.text_at(56, 760, "Invoice 2026-0418")
  end)
  |> Tincture.add_bookmark("Invoice 2026-0418", 1)
  |> Tincture.tag(:p, fn pdf ->
    pdf
    |> Tincture.set_font("Body", 11)
    |> Tincture.text_at(56, 730, "Total due: 2,023.00 EUR")
  end)
end)
|> Tincture.attach_facturx(xml, modified: ~U[2026-12-22 09:00:00Z])
|> Tincture.save("invoice.pdf")
```

`:modified` is the date the XML was last changed. The standard asks for it,
and Tincture never takes it from the clock, so the same input always gives the
same file.

`:a3a` is the accessible level of PDF/A-3, the one the standard recommends,
and needs a tagged document. For an untagged one, use `:a3b`, or `:a3u`, whose
text can also be extracted.

[`examples/facturx.exs`](https://github.com/thatsme/tincture/blob/main/examples/facturx.exs)
is a full invoice with a table, totals and payment details. It makes the page
and the XML from the same data, which is the simplest way to keep them in
agreement.

## Profiles

A profile says how much of the invoice the XML holds. The XML names its own,
in its guideline identifier, and Tincture reads it from there.

| Profile | Holds | File name |
|---|---|---|
| MINIMUM, BASIC WL | a summary, not a complete invoice | `factur-x.xml` |
| BASIC | the essential invoice, with its lines | `factur-x.xml` |
| EN 16931 | everything in the European standard | `factur-x.xml` |
| EXTENDED | more than the European standard | `factur-x.xml` |
| XRECHNUNG | Germany's XRechnung 3.0 | `xrechnung.xml` |

EN 16931 is the usual choice.

- **Germany:** MINIMUM and BASIC WL do not meet its requirement for an
  electronic invoice.
- **France:** an EXTENDED-CTC-FR invoice goes in a PDF as EXTENDED, with the
  identifier `urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:extended`.
  The identifier ending in `extended-ctc-fr` is for an XML file sent on its
  own (AFNOR XP Z12-012 version 1.5, Annex A).

What an invoice must contain, and from when, is set by each country. The
[EN 16931](https://ec.europa.eu/digital-building-blocks/sites/display/DIGITAL/eInvoicing)
pages of the European Commission are a starting point.

## Supporting documents

`attach_file/4` adds a file next to the invoice, such as a timesheet:

```elixir
xml = File.read!("invoice.xml")

Tincture.new()
|> Tincture.set_pdf_a(:a3b)
|> Tincture.register_ttf_font("Body", "Body.ttf")
|> Tincture.set_font("Body", 11)
|> Tincture.text_at(56, 730, "Total due: 2,023.00 EUR")
|> Tincture.attach_facturx(xml, modified: ~U[2026-12-22 09:00:00Z])
|> Tincture.attach_file("timesheet.csv", "day,hours\n2026-12-18,6\n",
  mime_type: "text/csv",
  relationship: :supplement,
  description: "Hours worked on site"
)
|> Tincture.save("invoice.pdf")
```

The standard limits supporting documents to PDF, TXT, GIF, TIFF, JPG, CSV,
XML, JSON, XLS, XLSX and ODS. A document carries one invoice: a second one
raises.

## Validating the result

Tincture does not validate the invoice. Two open-source tools do, and both run
from the command line, so they fit in an application's own CI:

- **[veraPDF](https://verapdf.org)** checks the container, PDF/A-3:

  ```bash
  docker run --rm -v "$PWD:/data" verapdf/cli:v1.30.2 --flavour 3a --format text /data/invoice.pdf
  ```

- **[Mustang](https://www.mustangproject.org/commandline/)** checks the
  Factur-X metadata, and the XML against the EN 16931 rules:

  ```bash
  java -jar Mustang-CLI-2.27.0.jar --action validate --source invoice.pdf
  ```

Use both. veraPDF does not read the invoice: it accepts one whose total does
not add up.

### Reading Mustang's report

The report has three verdicts, `<summary status="valid"/>`: for the PDF, for
the XML, and for the whole file. **Require all three.** In version 2.27.0 the
last one, and the exit status, follow the XML alone, so a file with wrong
metadata still exits with 0.

An error names the rule that was broken, from EN 16931 or the profile:

| Rule | Meaning |
|---|---|
| `BR-02` | the invoice has no number |
| `BR-CO-15` | the total is not the net amount plus VAT |
| `BR-S-09` | a VAT amount is not its base times its rate |
| `BR-CO-09` | a VAT number does not start with its country code |
| `BR-CL-14` | a country code does not exist |

Notices are not faults. For an EN 16931 invoice from a German seller, they say
what it would need to be an XRechnung: a buyer reference (`BR-DE-15`), a seller
contact (`BR-DE-2`), an electronic address for each party
(`PEPPOL-EN16931-R010`, `-R020`), the business process (`-R001`), and
XRechnung's own identifier (`BR-DE-21`).

### What neither tool notices

- **The page and the XML disagree.** Both accept a page that shows another
  total. Make both from the same data, and test that the amounts in the XML
  appear in the text of the page.
- **An invalid IBAN**, or a due date before the invoice date. Check them where
  the invoice data is entered.

Tincture's CI runs both tools on an invoice in every profile, on every commit.
Those are results about those files: whether an invoice is correct, and legally
valid, depends on the XML it is given.

## When it raises

Each of these is an `ArgumentError` that says what to change:

| Cause | From |
|---|---|
| the XML is not a CII invoice, for example a UBL one | `attach_facturx/3` |
| the XML names no profile, several, or one that is not a Factur-X profile | `attach_facturx/3` |
| `:modified` is missing | `attach_facturx/3` |
| a second invoice in the same document | `attach_facturx/3`, `attach_file/4` |
| the document is not PDF/A-3 | `export/2`, `save/3` |
| a font that is not embedded, or `:a3a` without tags | `export/2`, `save/3` |

## Further reading

- `Tincture.attach_facturx/3`, `Tincture.attach_file/4` and
  `Tincture.set_pdf_a/2`
- The [design document](https://github.com/thatsme/tincture/blob/main/docs/design/facturx.md),
  with every value the standard fixes and where it comes from
- The [Factur-X specification](https://fnfe-mpe.org/factur-x/factur-x_en/)
