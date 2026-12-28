# Writes what scripts/measured_width_check.py checks: a page of texts in each of
# six fonts, and the width Tincture measures for each text.
#
#   mix run scripts/measured_width_documents.exs <out_dir>
#
# On each line a text stands twice: at the left, followed by a bar in the same
# string, which shows where the text ends, and at the right, in a paragraph
# aligned to a right margin. An embedded font has a file more, with
# `kerning: :gpos`. The last line of a
# page is a bar alone. widths.tsv holds: file, text, width, kerning in the font.
#
# The files that end in -broken are laid out by a measure that has kerning in it
# although none is drawn, as through 0.5.11.

alias Tincture.Font.{Context, Standard}
alias Tincture.Typography.RichText

[out] = System.argv()
File.mkdir_p!(out)

texts = ["1.111,11", "11.111.111,11", "1.234,56", "VAT No.", "Total", "AVATAR", "Yes, Type"]
size = 10
margin = 300

embedded = %{
  "LiberationSans" => "examples/fonts/LiberationSans-Regular.ttf",
  "LiberationSerif" => "examples/fonts/LiberationSerif-Regular.ttf"
}

document =
  Enum.reduce(embedded, Tincture.page_size(Tincture.new(), {400, 400}), fn {name, path}, pdf ->
    Tincture.register_ttf_font(pdf, name, path)
  end)

kerning = fn font, text ->
  {pairs, units} =
    case document.embedded_fonts[font] do
      nil ->
        {:ok, metrics} = Standard.fetch_metrics(font)
        {metrics.kern_by_code, 1000}

      %{ttf_metrics: metrics} ->
        {metrics.gpos_pair_kerns, metrics.units_per_em}
    end

  text
  |> String.to_charlist()
  |> Enum.chunk_every(2, 1, :discard)
  |> Enum.map(fn [left, right] -> Map.get(pairs, {left, right}, 0) end)
  |> Enum.sum()
  |> Kernel.*(size / units)
end

rows =
  for font <- ["Helvetica", "Helvetica-Bold", "Times-Roman", "Times-Bold" | Map.keys(embedded)],
      kind <- ["", "-broken"] ++ if(is_map_key(embedded, font), do: ["-gpos"], else: []) do
    option = if kind == "-gpos", do: :gpos, else: :off
    context = Context.from_pdf(document, kerning: option)
    lines = Enum.with_index(texts)

    pdf =
      Enum.reduce(lines, Tincture.set_font(document, font, size), fn {text, line}, pdf ->
        y = 380 - 20 * line
        moved = if kind == "-broken", do: -kerning.(font, text), else: 0
        rich = RichText.from_plain(text, font: font, size: size)

        pdf
        |> Tincture.set_font(font, size)
        |> Tincture.text_at_with_fallback(20, y, text <> "|", [], kerning: option)
        |> Tincture.text_paragraph(margin - 200 + moved, y, rich, 200, align: :right, kerning: option)
      end)

    pdf =
      pdf |> Tincture.set_font(font, size) |> Tincture.text_at(20, 380 - 20 * length(texts), "|")

    File.write!(Path.join(out, font <> kind <> ".pdf"), Tincture.export(pdf))

    for text <- texts do
      moved = if kind == "-broken", do: kerning.(font, text), else: 0
      width = Context.text_width(context, font, size, text) + moved
      "#{font}#{kind}\t#{text}\t#{width}\t#{kerning.(font, text)}\n"
    end
  end

File.write!(Path.join(out, "widths.tsv"), rows)
