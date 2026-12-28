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
        |> Tincture.text_paragraph(margin - 200 + moved, y, rich, 200,
          align: :right,
          kerning: option
        )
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

# The second part: a column of text for each file, set with fallback fonts, with
# ligatures and with both. columns.tsv holds: file, whether the text is turned,
# whether it is justified, and for each line how far it ends from the margin.
#
# "Ligatures" is Liberation Sans with ligatures, which it does not have: other
# letters of it stand for them, none as wide as the letters they replace.
#
# The files that end in -broken are laid out as through 0.5.12: the lines are
# broken and placed by the widths in the font that was asked for, without
# ligatures, and the words are then drawn as they are now.

alias Tincture.Typography
alias Tincture.Typography.RichText.{Space, Word}

ligatures = %{"ffl" => "ﬄ", "ffi" => "ﬃ", "ff" => "ﬀ", "fi" => "ﬁ", "fl" => "ﬂ"}
stand_ins = %{"ﬄ" => ?i, "ﬃ" => ?o, "ﬀ" => ?m, "ﬁ" => ?W, "ﬂ" => ?w}
sans = document.embedded_fonts["LiberationSans"]

with_ligatures =
  update_in(sans.ttf_metrics, fn metrics ->
    glyphs = for {<<code::utf8>>, letter} <- stand_ins, do: {code, metrics.cmap_by_code[letter]}

    Map.merge(metrics, %{
      cmap_by_code: Map.merge(metrics.cmap_by_code, Map.new(glyphs)),
      gsub_ligatures: ligatures,
      gsub_ligatures_all: ligatures,
      gsub_substitutions_all: ligatures,
      gsub_features: ["liga"],
      gsub_scripts: ["latn"]
    })
  end)

# A page that holds the broken lines too: pdf.js leaves out what is not on it.
document =
  put_in(document.embedded_fonts["Ligatures"], with_ligatures)
  |> Tincture.page_size({1100, 1100})

{left, top, column, leading} = {100, 360, 200, 20}
right = left + column
plain = Context.from_pdf(document)

latin =
  "The office gave a fluffy, efficient and affluent first information on typography, " <>
    "responsibility and accessibility. Total 1.111,11 AVATAR, and a final reflection " <>
    "on different configurations of satisfying difficulty and of offline certification."

mixed =
  "Αθήνα είναι office responsibility μεγάλη πόλη. Договор вступает first affluent " <>
    "information ΤΥΠΟΣ 1.111,11Ω accessibility силу после efficient подписания " <>
    "Total λόγος typography Жук AVATAR fluffy αβγδ considerable документ."

hebrew = String.duplicate("שלום עולם office תודה רבה first מסמך חדש fluffy ארוך מאוד ", 5)

modes = [
  {"fallback", "Helvetica", mixed, [fallback_fonts: ["LiberationSans"]]},
  {"ligatures", "Ligatures", latin, [shaping: :gsub_ligatures]},
  {"both", "Helvetica", mixed, [fallback_fonts: ["Ligatures"], shaping: :gsub_ligatures]}
]

layouts = [
  {"right", [align: :right]},
  {"justified", [align: :justified]},
  {"rotated", [align: :right, rotate: 90]},
  {"hyphenated", [align: :right, hyphenate: :en_gb]},
  {"bidi", [align: :right, bidi: :basic]}
]

# The words of a line from left to right, as `bidi: :basic` puts them: the first
# word gives the line its direction.
visual = fn tokens ->
  rtl? = fn text -> text =~ ~r/^\p{Hebrew}/u end

  {directions, _last} =
    Enum.map_reduce(tokens, nil, fn
      %Word{text: text}, _last -> {rtl?.(text), rtl?.(text)}
      %Space{}, last -> {last, last}
    end)

  tokens
  |> Enum.zip(directions)
  |> Enum.chunk_by(&elem(&1, 1))
  |> then(&if(hd(directions), do: Enum.reverse(&1), else: &1))
  |> Enum.flat_map(fn
    [{_token, true} | _] = run ->
      for {token, _} <- Enum.reverse(run), do: %{token | text: String.reverse(token.text)}

    run ->
      Enum.map(run, &elem(&1, 0))
  end)
end

draw_broken = fn pdf, rich, font, opts ->
  layout = Keyword.take(opts, [:align, :hyphenate])
  drawing = Keyword.take(opts, [:shaping])
  fallback = Keyword.get(opts, :fallback_fonts, [])
  measured = RichText.remeasure(rich, plain)

  lines =
    Typography.layout_paragraph(
      measured,
      column,
      [context: plain, line_height: leading] ++ layout
    )

  Enum.reduce(lines, pdf, fn line, pdf ->
    tokens = if opts[:bidi], do: visual.(line.tokens), else: line.tokens

    {pdf, _x} =
      Enum.reduce(tokens, {pdf, line.x}, fn
        %Space{width: width}, {pdf, x} ->
          {pdf, x + width}

        %Word{text: text}, {pdf, x} ->
          # Where it ends is read from what is drawn, and is the same turned or not.
          probe = document |> Tincture.set_font(font, size)
          probe = Tincture.text_at_with_fallback(probe, x, 0, text, fallback, drawing)

          ends =
            for {:text_at, at, _, piece, {name, _}} <- probe.operations,
                do: at + Context.text_width(plain, name, size, piece)

          pdf = Tincture.set_font(pdf, font, size)

          pdf =
            if opts[:rotate],
              do:
                Tincture.text_at_rotated_with_fallback(
                  pdf,
                  left - line.y,
                  top + x,
                  90,
                  text,
                  fallback,
                  drawing
                ),
              else:
                Tincture.text_at_with_fallback(
                  pdf,
                  left + x,
                  top + line.y,
                  text,
                  fallback,
                  drawing
                )

          {pdf, Enum.max(ends)}
      end)

    pdf
  end)
end

# How far each line ends from the margin, by the operations: what the engines are
# to see. In a file that is not broken it has to be nothing.
line_ends = fn pdf ->
  places =
    for operation <- pdf.operations do
      case operation do
        {:text_at, x, y, text, {font, _}} ->
          {x, y, text, font}

        {:text_at_rotated, x, y, _angle, text, {font, _}} ->
          {left + y - top, top - x + left, text, font}

        _other ->
          nil
      end
    end

  places
  |> Enum.reject(&is_nil/1)
  |> Enum.group_by(fn {_x, y, _text, _font} -> round((top - y) / leading) end)
  |> Enum.sort()
  |> Enum.map(fn {_line, pieces} ->
    ends = for {x, _y, text, font} <- pieces, do: x + Context.text_width(plain, font, size, text)
    Enum.max(ends) - right
  end)
end

rows =
  for {mode, font, text, how} <- modes,
      {layout, opts} <- layouts,
      kind <- ["", "-gpos", "-broken"] do
    name = "column-#{mode}-#{layout}#{kind}"

    rich =
      RichText.from_plain(if(layout == "bidi", do: hebrew, else: text), font: font, size: size)

    opts = opts ++ how

    pdf =
      if kind == "-broken" do
        draw_broken.(document, rich, font, opts)
      else
        kerning = if kind == "-gpos", do: :gpos, else: :off
        opts = [kerning: kerning, line_height: leading] ++ opts
        Tincture.text_paragraph(document, left, top, rich, column, opts)
      end

    File.write!(Path.join(out, name <> ".pdf"), Tincture.export(pdf))
    ends = Enum.map_join(line_ends.(pdf), " ", &Float.round(&1 / 1, 4))
    "#{name}\t#{layout == "rotated"}\t#{layout == "justified"}\t#{ends}\n"
  end

File.write!(Path.join(out, "columns.tsv"), rows)
