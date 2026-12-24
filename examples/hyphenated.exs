Code.require_file("support/checks.exs", __DIR__)
Code.require_file("support/fonts.exs", __DIR__)

# Hyphenated paragraphs: one text in three narrow columns.
#
# Justified text in a narrow column has few spaces to stretch. The first column
# breaks lines at spaces only. The second divides words, by the patterns of the
# language given with :hyphenate. The third does so too, and breaks the
# paragraph as a whole, which evens out the spaces with fewer hyphens.
#
# Then the text once more, through the columns of a page template. The template has a
# page size of its own, and a paragraph that goes on in the next column or on the
# next page stays one paragraph for a reader.
#
# The document is tagged. A hyphen added at the end of a line is marked as a soft
# one, so that a reader puts the word together again; the hyphens that the text
# has, as in "well-known", are left as they are.

alias Tincture.Typography.RichText
alias Tincture.Typography.RichText.Run

page_w = 595
page_h = 842
margin = 50
gutter = 44
column_w = (page_w - 2 * margin - 2 * gutter) / 3

ink = {0.13, 0.14, 0.16}
accent = {0.06, 0.35, 0.55}

{pdf, embedded?} =
  Tincture.new()
  |> Tincture.page_size(:a4)
  |> Tincture.set_metadata(
    title: "Hyphenated paragraphs",
    author: "Northgate Instruments Ltd",
    subject: "One text in three narrow columns"
  )
  |> Tincture.set_language("en-GB")
  |> Examples.Fonts.register("Body", "Sans")

body = Examples.Fonts.resolve("Body", embedded?)
sans = Examples.Fonts.resolve("Sans", embedded?)

text = fn string -> %Run{text: string, font: body, size: 10.5} end
strong = fn string -> %Run{text: string, font: sans, size: 9.5} end

paragraphs = [
  [
    text.(
      "Typesetters have always divided words. A well-known difficulty of narrow " <>
        "newspaper columns is that a line holds only a handful of words, so that " <>
        "every justified line distributes its remaining width over three or four " <>
        "spaces. Without hyphenation the result is irregular: conspicuous gaps in " <>
        "one line and comfortable spacing in the next."
    )
  ],
  [
    text.("Automatic "),
    strong.("hyphenation"),
    text.(
      " needs a dictionary-independent method. Franklin Liang's algorithm, " <>
        "developed for TeX, recognises permissible divisions from a comparatively " <>
        "small collection of letter patterns, including exceptions to exceptions. " <>
        "Language-specific patterns are indispensable, because pronunciation and " <>
        "etymology determine where a word may be separated."
    )
  ],
  [
    text.(
      "A long-established rule-of-thumb keeps dividing words for a last resort in " <>
        "generously proportioned columns, though it is unavoidable in narrow ones. Considering the paragraph as a whole produces " <>
        "noticeably fewer hyphens than filling one line after another, and avoids " <>
        "successive lines that all finish with one."
    )
  ]
]

columns = [
  {"NOT HYPHENATED", [line_break: :optimal]},
  {"LINE BY LINE", [line_break: :greedy, hyphenate: :en_gb]},
  {"PARAGRAPH AS A WHOLE", [line_break: :optimal, hyphenate: :en_gb]}
]

line_height = 14
top = page_h - 150

template =
  Tincture.Layout.Template.new(
    page_size: {420, 298},
    margins: {40, 40, 40, 30},
    columns: 2,
    gutter: 24,
    header_height: 48
  )
  |> Tincture.Layout.Template.with_header("Hyphenated paragraphs", font: sans, size: 8)
  |> Tincture.Layout.Template.with_footer("{page}", font: sans, size: 8)

flow = fn pdf ->
  Tincture.tag(Tincture.add_page(pdf), :section, [title: "THROUGH COLUMNS AND PAGES"], fn pdf ->
    pdf =
      Tincture.tag(pdf, :h2, fn pdf ->
        pdf
        |> Tincture.set_fill_color(accent)
        |> Tincture.set_font(sans, 8)
        |> Tincture.text_at(40, 298 - 40 - 24, "THROUGH COLUMNS AND PAGES")
      end)
      |> Tincture.add_bookmark("THROUGH COLUMNS AND PAGES", pdf.current_page)
      |> Tincture.set_fill_color(ink)

    {pdf, _result} =
      Tincture.Layout.Template.render_document(
        pdf,
        template,
        paragraphs |> Enum.intersperse([text.("\n")]) |> List.flatten() |> RichText.from_runs(),
        align: :justified,
        line_break: :optimal,
        hyphenate: :en_gb,
        line_height: line_height
      )

    pdf
  end)
end

pdf =
  Tincture.tag(pdf, :document, fn pdf ->
    pdf =
      Tincture.tag(pdf, :h1, fn pdf ->
        pdf
        |> Tincture.set_fill_color(ink)
        |> Tincture.set_font(body, 22)
        |> Tincture.text_at(margin, page_h - 90, "Hyphenated paragraphs")
      end)

    columns
    |> Enum.with_index()
    |> Enum.reduce(pdf, fn {{heading, opts}, index}, pdf ->
      x = margin + index * (column_w + gutter)

      Tincture.tag(pdf, :section, [title: heading], fn pdf ->
        pdf =
          Tincture.tag(pdf, :h2, fn pdf ->
            pdf
            |> Tincture.set_fill_color(accent)
            |> Tincture.set_font(sans, 8)
            |> Tincture.text_at(x, top + 24, heading)
          end)
          |> Tincture.add_bookmark(heading, pdf.current_page)
          |> Tincture.set_fill_color(ink)

        # A box tags its text as a paragraph, since the document is being tagged.
        {pdf, _y} =
          Enum.reduce(paragraphs, {pdf, top}, fn runs, {pdf, y} ->
            {pdf, result} =
              Tincture.Layout.Box.flow_text(
                pdf,
                x,
                y,
                column_w,
                600,
                RichText.from_runs(runs),
                [align: :justified, line_height: line_height] ++ opts
              )

            {pdf, y - (length(result.lines) + 0.6) * line_height}
          end)

        pdf
      end)
    end)
    |> flow.()
  end)

binary = Tincture.export(pdf, compress: Examples.Fonts.compress?())
path = Examples.Fonts.output_path("hyphenated.pdf")
File.write!(path, binary)

file_size = byte_size(binary)
binary = Examples.Checks.inflated(binary)
soft = length(Regex.scan(~r/<FEFF00AD>/, binary))

IO.puts("wrote #{Path.relative_to_cwd(path)} — #{file_size} bytes")
IO.puts("hyphens added, each marked as a soft one: #{soft}")
