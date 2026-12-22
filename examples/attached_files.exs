Code.require_file("support/fonts.exs", __DIR__)
Code.require_file("support/checks.exs", __DIR__)

# A document that carries the data behind it.
#
# A price list a person reads, with the same prices as a CSV file for a
# spreadsheet and the notes that go with them, both embedded in the PDF. A
# reader lists them in its attachments panel, to open or save.
#
# PDF/A-3 is the archival level that allows this: part 2 allows only
# attachments that are themselves PDF/A. Verify it:
#
#     verapdf --flavour 3u examples/output/attached_files.pdf

page_h = 842
margin = 56

ink = {0.13, 0.14, 0.16}
muted = {0.42, 0.45, 0.50}

{pdf, embedded?} =
  Tincture.new()
  |> Tincture.page_size(:a4)
  |> Tincture.set_metadata(
    title: "Price list 2027",
    author: "Northgate Instruments Ltd"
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

# The table on the page and the CSV come from the same rows, so they agree.
# Tincture cannot see whether an attachment matches the document.
prices = [
  ["Item", "Description", "Price EUR"],
  ["FM-220", "Flow meter", "1480.00"],
  ["PT-110", "Pressure transmitter", "615.00"],
  ["TC-045", "Thermocouple, type K", "48.50"]
]

csv = Enum.map_join(prices, "", fn row -> Enum.map_join(row, ",", &~s("#{&1}")) <> "\r\n" end)

notes = """
Prices exclude VAT and delivery.
They apply from 1 January 2027 until a new list replaces them.
"""

# The date is given, not read from the clock, so building the document twice
# writes the same bytes.
modified = ~U[2026-12-22 09:00:00Z]

pdf =
  pdf
  |> Tincture.set_language("en-GB")
  |> Tincture.set_pdf_a(:a3u)
  |> Tincture.set_fill_color(ink)
  |> Tincture.set_font(body, 21)
  |> Tincture.text_at(margin, page_h - 92, "Price list 2027")
  |> Tincture.set_fill_color(muted)
  |> Tincture.set_font(sans, 9)
  |> Tincture.text_at(margin, page_h - 110, "Northgate Instruments Ltd")
  |> Tincture.set_fill_color(ink)

{pdf, _table} =
  Tincture.Layout.Table.render(pdf, margin, page_h - 150, :auto, prices,
    header_rows: 1,
    font: body,
    header_font: sans,
    font_size: 10,
    padding: 7,
    row_height: 25,
    table_width: 595 - margin * 2
  )

pdf =
  pdf
  |> Tincture.set_fill_color(muted)
  |> Tincture.set_font(sans, 9)
  |> Tincture.text_at(margin, page_h - 280, "Attached: prices.csv and Préavis – notes.txt")
  |> Tincture.attach_file("prices.csv", csv,
    mime_type: "text/csv",
    relationship: :data,
    description: "The prices on this page, for a spreadsheet",
    modified: modified
  )
  # A name may hold any characters; outside ASCII it is written as UTF-16.
  |> Tincture.attach_file("Préavis – notes.txt", notes,
    mime_type: "text/plain",
    relationship: :supplement,
    description: "Terms that apply to the prices",
    modified: modified
  )

binary =
  if embedded?,
    do: Tincture.export(pdf, compress: Examples.Fonts.compress?()),
    else: Tincture.export(pdf, enforce: false, compress: Examples.Fonts.compress?())

path = Examples.Fonts.output_path("attached_files.pdf")
File.write!(path, binary)

file_size = byte_size(binary)
binary = Examples.Checks.inflated(binary)

IO.puts("wrote #{Path.relative_to_cwd(path)} — #{file_size} bytes")

checks = [
  {"PDF/A-3 declared", "set_pdf_a/2", binary =~ "<pdfaid:part>3</pdfaid:part>"},
  {"two files embedded", "attach_file/4",
   length(Regex.scan(~r|/Type /EmbeddedFile |, binary)) == 2},
  {"contents as given", "attach_file/4", binary =~ csv and binary =~ notes},
  {"listed for a reader", "/EmbeddedFiles", binary =~ "/Names << /EmbeddedFiles"},
  {"associated with the document", "/AF", binary =~ ~r|/AF \[\d+ 0 R \d+ 0 R\]|},
  {"fonts embedded", "register_ttf",
   if(embedded?, do: {:note, "ok"}, else: {:note, "NO - standard 14 in use"})}
]

IO.puts("""

#{Examples.Checks.table(checks)}

Verify:

    verapdf --flavour 3u #{Path.relative_to_cwd(path)}
""")

Examples.Checks.halt_if_missing(checks)
