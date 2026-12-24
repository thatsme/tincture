Code.require_file("support/fonts.exs", __DIR__)
Code.require_file("support/checks.exs", __DIR__)

# An electronic invoice: Factur-X, called ZUGFeRD in Germany.
#
# One invoice in two forms in one file. A person reads the page; accounting
# software reads the XML embedded in it. The document is tagged and claims
# PDF/A-3a and PDF/UA-1, so the page is accessible as well. Verify it:
#
#     verapdf --flavour 3a  examples/output/facturx.pdf
#     verapdf --flavour ua1 examples/output/facturx.pdf
#
# and the invoice in it with a Factur-X validator, as scripts/facturx_check.exs
# does with Mustang.

alias Tincture.Layout.Table

page_w = 595
page_h = 842
margin = 56
content_w = page_w - margin * 2

ink = {0.13, 0.14, 0.16}
muted = {0.42, 0.45, 0.50}
accent = {0.06, 0.35, 0.55}

# --- the invoice ----------------------------------------------------------
# The page and the XML are both made from this, so they cannot disagree. The
# standard requires them to agree, and Tincture cannot check it. Amounts are
# whole cents: an invoice's totals have to add up exactly.

invoice = %{
  number: "NGI-2026-0418",
  issued: ~D[2026-12-22],
  delivered: ~D[2026-12-18],
  due: ~D[2027-01-21],
  iban: "DE89370400440532013000",
  vat_rate: 19,
  seller: %{
    name: "Northgate Instruments GmbH",
    street: "Speicherweg 7",
    postcode: "20457",
    city: "Hamburg",
    vat_id: "DE123456789"
  },
  buyer: %{
    name: "Harlow Prozesstechnik GmbH",
    street: "Industriestraße 14",
    postcode: "50735",
    city: "Köln",
    vat_id: "DE987654321"
  },
  # Description, quantity, unit code (UN/ECE Rec 20) and its name, unit price.
  lines: [
    {"Calibration of flow meter FM-220", 2, "H87", "pcs", 34_000},
    {"Replacement sensor housing, stainless", 4, "H87", "pcs", 11_250},
    {"Engineer on site", 6, "HUR", "hours", 9_500}
  ]
}

net = invoice.lines |> Enum.map(fn {_, quantity, _, _, price} -> quantity * price end) |> Enum.sum()
vat = round(net * invoice.vat_rate / 100)
gross = net + vat

amount = fn cents ->
  "#{div(cents, 100)}.#{cents |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")}"
end

day = &Calendar.strftime(&1, "%d %B %Y")

# --- the XML --------------------------------------------------------------
# In a real system this comes from the accounting software or an e-invoicing
# library: Tincture embeds the XML and does not produce it. It is written out
# here to keep the example in one file. Profile EN 16931, in the UN/CEFACT
# Cross Industry Invoice syntax.

escape = fn text ->
  text |> String.replace("&", "&amp;") |> String.replace("<", "&lt;")
end

xml_date = &~s(<udt:DateTimeString format="102">#{Calendar.strftime(&1, "%Y%m%d")}</udt:DateTimeString>)

xml_party = fn party ->
  """
          <ram:Name>#{escape.(party.name)}</ram:Name>
          <ram:PostalTradeAddress>
            <ram:PostcodeCode>#{party.postcode}</ram:PostcodeCode>
            <ram:LineOne>#{escape.(party.street)}</ram:LineOne>
            <ram:CityName>#{escape.(party.city)}</ram:CityName>
            <ram:CountryID>DE</ram:CountryID>
          </ram:PostalTradeAddress>
          <ram:SpecifiedTaxRegistration>
            <ram:ID schemeID="VA">#{party.vat_id}</ram:ID>
          </ram:SpecifiedTaxRegistration>
  """
end

xml_lines =
  invoice.lines
  |> Enum.with_index(1)
  |> Enum.map_join("", fn {{description, quantity, unit, _name, price}, number} ->
    """
        <ram:IncludedSupplyChainTradeLineItem>
          <ram:AssociatedDocumentLineDocument>
            <ram:LineID>#{number}</ram:LineID>
          </ram:AssociatedDocumentLineDocument>
          <ram:SpecifiedTradeProduct>
            <ram:Name>#{escape.(description)}</ram:Name>
          </ram:SpecifiedTradeProduct>
          <ram:SpecifiedLineTradeAgreement>
            <ram:NetPriceProductTradePrice>
              <ram:ChargeAmount>#{amount.(price)}</ram:ChargeAmount>
            </ram:NetPriceProductTradePrice>
          </ram:SpecifiedLineTradeAgreement>
          <ram:SpecifiedLineTradeDelivery>
            <ram:BilledQuantity unitCode="#{unit}">#{quantity}</ram:BilledQuantity>
          </ram:SpecifiedLineTradeDelivery>
          <ram:SpecifiedLineTradeSettlement>
            <ram:ApplicableTradeTax>
              <ram:TypeCode>VAT</ram:TypeCode>
              <ram:CategoryCode>S</ram:CategoryCode>
              <ram:RateApplicablePercent>#{invoice.vat_rate}</ram:RateApplicablePercent>
            </ram:ApplicableTradeTax>
            <ram:SpecifiedTradeSettlementLineMonetarySummation>
              <ram:LineTotalAmount>#{amount.(quantity * price)}</ram:LineTotalAmount>
            </ram:SpecifiedTradeSettlementLineMonetarySummation>
          </ram:SpecifiedLineTradeSettlement>
        </ram:IncludedSupplyChainTradeLineItem>
    """
  end)

xml = """
<?xml version="1.0" encoding="UTF-8"?>
<rsm:CrossIndustryInvoice
    xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100"
    xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100"
    xmlns:udt="urn:un:unece:uncefact:data:standard:UnqualifiedDataType:100">
  <rsm:ExchangedDocumentContext>
    <ram:GuidelineSpecifiedDocumentContextParameter>
      <ram:ID>urn:cen.eu:en16931:2017</ram:ID>
    </ram:GuidelineSpecifiedDocumentContextParameter>
  </rsm:ExchangedDocumentContext>
  <rsm:ExchangedDocument>
    <ram:ID>#{invoice.number}</ram:ID>
    <ram:TypeCode>380</ram:TypeCode>
    <ram:IssueDateTime>#{xml_date.(invoice.issued)}</ram:IssueDateTime>
  </rsm:ExchangedDocument>
  <rsm:SupplyChainTradeTransaction>
#{xml_lines}\
    <ram:ApplicableHeaderTradeAgreement>
      <ram:SellerTradeParty>
#{xml_party.(invoice.seller)}\
      </ram:SellerTradeParty>
      <ram:BuyerTradeParty>
#{xml_party.(invoice.buyer)}\
      </ram:BuyerTradeParty>
    </ram:ApplicableHeaderTradeAgreement>
    <ram:ApplicableHeaderTradeDelivery>
      <ram:ActualDeliverySupplyChainEvent>
        <ram:OccurrenceDateTime>#{xml_date.(invoice.delivered)}</ram:OccurrenceDateTime>
      </ram:ActualDeliverySupplyChainEvent>
    </ram:ApplicableHeaderTradeDelivery>
    <ram:ApplicableHeaderTradeSettlement>
      <ram:InvoiceCurrencyCode>EUR</ram:InvoiceCurrencyCode>
      <ram:SpecifiedTradeSettlementPaymentMeans>
        <ram:TypeCode>58</ram:TypeCode>
        <ram:PayeePartyCreditorFinancialAccount>
          <ram:IBANID>#{invoice.iban}</ram:IBANID>
        </ram:PayeePartyCreditorFinancialAccount>
      </ram:SpecifiedTradeSettlementPaymentMeans>
      <ram:ApplicableTradeTax>
        <ram:CalculatedAmount>#{amount.(vat)}</ram:CalculatedAmount>
        <ram:TypeCode>VAT</ram:TypeCode>
        <ram:BasisAmount>#{amount.(net)}</ram:BasisAmount>
        <ram:CategoryCode>S</ram:CategoryCode>
        <ram:RateApplicablePercent>#{invoice.vat_rate}</ram:RateApplicablePercent>
      </ram:ApplicableTradeTax>
      <ram:SpecifiedTradePaymentTerms>
        <ram:DueDateDateTime>#{xml_date.(invoice.due)}</ram:DueDateDateTime>
      </ram:SpecifiedTradePaymentTerms>
      <ram:SpecifiedTradeSettlementHeaderMonetarySummation>
        <ram:LineTotalAmount>#{amount.(net)}</ram:LineTotalAmount>
        <ram:TaxBasisTotalAmount>#{amount.(net)}</ram:TaxBasisTotalAmount>
        <ram:TaxTotalAmount currencyID="EUR">#{amount.(vat)}</ram:TaxTotalAmount>
        <ram:GrandTotalAmount>#{amount.(gross)}</ram:GrandTotalAmount>
        <ram:DuePayableAmount>#{amount.(gross)}</ram:DuePayableAmount>
      </ram:SpecifiedTradeSettlementHeaderMonetarySummation>
    </ram:ApplicableHeaderTradeSettlement>
  </rsm:SupplyChainTradeTransaction>
</rsm:CrossIndustryInvoice>
"""

# --- the page -------------------------------------------------------------

{pdf, embedded?} =
  Tincture.new()
  |> Tincture.page_size(:a4)
  |> Tincture.set_metadata(
    title: "Invoice #{invoice.number}",
    author: invoice.seller.name,
    subject: "Invoice #{invoice.number} to #{invoice.buyer.name}"
  )
  |> Examples.Fonts.register("Body", "Sans")

unless embedded? do
  IO.puts("""
  No embeddable TrueType font was found on this machine, so this document falls
  back to the standard 14 fonts, which PDF/A forbids. The document below is
  exported with `enforce: false`: it is still produced, and it will not
  validate.
  """)
end

body = Examples.Fonts.resolve("Body", embedded?)
sans = Examples.Fonts.resolve("Sans", embedded?)

heading = fn pdf, level, x, y, text, size, colour, font ->
  pdf
  |> Tincture.tag(level, fn pdf ->
    pdf
    |> Tincture.set_fill_color(colour)
    |> Tincture.set_font(font, size)
    |> Tincture.text_at(x, y, text)
  end)
  |> Tincture.add_bookmark(text, pdf.current_page)
end

# One paragraph of short lines, each on its own line.
block = fn pdf, x, y, lines ->
  Tincture.tag(pdf, :p, fn pdf ->
    pdf = pdf |> Tincture.set_fill_color(ink) |> Tincture.set_font(body, 10)

    lines
    |> Enum.with_index()
    |> Enum.reduce(pdf, fn {line, index}, pdf ->
      Tincture.text_at(pdf, x, y - index * 14, line)
    end)
  end)
end

party = fn party ->
  [
    party.name,
    party.street,
    "#{party.postcode} #{party.city}, Germany",
    "VAT ID #{party.vat_id}"
  ]
end

table = fn pdf, y, rows, options ->
  {pdf, _table} =
    pdf
    |> Tincture.set_fill_color(ink)
    |> Table.render(
      margin,
      y,
      :auto,
      rows,
      [
        font: body,
        header_font: sans,
        font_size: 10,
        padding: 7,
        row_height: 25,
        table_width: content_w
      ] ++ options
    )

  pdf
end

lines =
  [["Description", "Quantity", "Unit price EUR", "Amount EUR"]] ++
    for {description, quantity, _unit, name, price} <- invoice.lines do
      [description, "#{quantity} #{name}", amount.(price), amount.(quantity * price)]
    end ++ [["Net total", "", "", amount.(net)]]

totals = [
  ["", "Amount EUR"],
  ["VAT #{invoice.vat_rate}% on #{amount.(net)}", amount.(vat)],
  ["Total due", amount.(gross)]
]

pdf =
  pdf
  |> Tincture.set_language("en-GB")
  # The accessible level of PDF/A-3, which Factur-X recommends.
  |> Tincture.set_pdf_a(:a3a)
  |> Tincture.tag(:document, fn pdf ->
    pdf
    |> heading.(:h1, margin, page_h - 92, "Invoice #{invoice.number}", 21, ink, body)
    |> Tincture.tag(:p, fn pdf ->
      pdf
      |> Tincture.set_fill_color(muted)
      |> Tincture.set_font(sans, 9)
      |> Tincture.text_at(
        margin,
        page_h - 112,
        "Issued #{day.(invoice.issued)} · Delivered #{day.(invoice.delivered)}"
      )
    end)
    |> heading.(:h2, margin, page_h - 150, "FROM", 8, accent, sans)
    |> block.(margin, page_h - 168, party.(invoice.seller))
    |> heading.(:h2, 320, page_h - 150, "TO", 8, accent, sans)
    |> block.(320, page_h - 168, party.(invoice.buyer))
    |> heading.(:h2, margin, page_h - 250, "SERVICES", 8, accent, sans)
    |> table.(page_h - 264, lines, header_rows: 1)
    |> heading.(:h2, margin, page_h - 425, "TOTALS", 8, accent, sans)
    |> table.(page_h - 439, totals, header_rows: 1)
    |> heading.(:h2, margin, page_h - 550, "PAYMENT", 8, accent, sans)
    |> block.(margin, page_h - 568, [
      "Please pay #{amount.(gross)} EUR by #{day.(invoice.due)} by SEPA credit transfer.",
      "IBAN #{invoice.iban}"
    ])
  end)
  # The profile is read from the XML, so the metadata cannot name another one.
  # The date is given, not read from the clock.
  |> Tincture.attach_facturx(xml, modified: ~U[2026-12-22 09:00:00Z])

binary =
  if embedded?,
    do: Tincture.export(pdf, compress: Examples.Fonts.compress?()),
    else: Tincture.export(pdf, enforce: false, compress: Examples.Fonts.compress?())

path = Examples.Fonts.output_path("facturx.pdf")
File.write!(path, binary)

file_size = byte_size(binary)
binary = Examples.Checks.inflated(binary)

IO.puts("wrote #{Path.relative_to_cwd(path)} — #{file_size} bytes")

checks = [
  {"PDF/A-3 declared", "set_pdf_a/2", binary =~ "<pdfaid:part>3</pdfaid:part>"},
  {"invoice embedded as given", "attach_facturx/3", binary =~ xml},
  {"under the standard's name", "/UF", binary =~ "/UF (factur-x.xml)"},
  {"associated with the document", "/AF", binary =~ ~r|/AF \[\d+ 0 R\]|},
  {"profile in the metadata", "fx:ConformanceLevel",
   binary =~ "<fx:ConformanceLevel>EN 16931</fx:ConformanceLevel>"},
  {"tagged (needed for 3a)", "tag/4", binary =~ "/StructTreeRoot"},
  {"fonts embedded", "register_ttf",
   if(embedded?, do: {:note, "ok"}, else: {:note, "NO - standard 14 in use"})}
]

IO.puts("""

#{Examples.Checks.table(checks)}

Verify:

    verapdf --flavour 3a  #{Path.relative_to_cwd(path)}
    verapdf --flavour ua1 #{Path.relative_to_cwd(path)}
""")

Examples.Checks.halt_if_missing(checks)
