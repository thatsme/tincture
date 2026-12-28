defmodule Tincture.MeasuredWidthTest do
  # A text is as wide on the page as it was measured. Through 0.5.11 the measure
  # had kerning in it, which is drawn only with `kerning: :gpos`, so text ran past
  # its margin.
  #
  # Text is laid out against a right margin in every way the library offers, and
  # the end of what is drawn is added up from the operations, character by
  # character, by the widths in Adobe's files or in the embedded font: not by the
  # measurement under test. scripts/measured_width_check.py does the same with a
  # finished file in two PDF engines.
  use ExUnit.Case, async: true

  alias Tincture.Font.{AFM, Context, Standard}
  alias Tincture.Layout.{Box, Table, Template}
  alias Tincture.PDF.Appearance
  alias Tincture.Typography.RichText

  @adobe "test/fixtures/standard_fonts/adobe.tsv"
  @columns %{
    "Courier" => 0,
    "Helvetica" => 1,
    "Helvetica-Bold" => 2,
    "Times-Roman" => 3,
    "Times-Bold" => 4,
    "Times-Italic" => 5,
    "Times-BoldItalic" => 6
  }

  # "Hyphens" is Liberation Sans with a kerning between every letter and a hyphen.
  # "Ligatures" is Liberation Sans with ligatures, which it does not have: other
  # letters of it stand for them, none as wide as the letters they replace.
  @embedded ["Sans", "Serif", "Hyphens", "Ligatures"]
  @ligatures %{"ffl" => "ﬄ", "ffi" => "ﬃ", "ff" => "ﬀ", "fi" => "ﬁ", "fl" => "ﬂ"}
  @stand_ins %{"ﬄ" => ?i, "ﬃ" => ?o, "ﬀ" => ?m, "ﬁ" => ?W, "ﬂ" => ?w}
  @fonts @embedded ++ Map.keys(@columns)

  @size 10
  @left 100
  @width 90
  @margin @left + @width

  @texts [
    "1.111,11",
    "€ 11.111,11",
    "VAT No. 117",
    "Total",
    "AVATAR AWAY",
    "Yesterday Watermarks information",
    "Typography, Various representative documentation. Total WAVE To. considerable",
    "Hyphenation of considerable documentation Typography 11.111,11 AVATAR information",
    "L'Avenir office Größe – fjord Type information Yes, P.O. representative Tyvek"
  ]

  setup_all do
    pdf =
      Tincture.new()
      |> Tincture.register_ttf_font("Sans", "examples/fonts/LiberationSans-Regular.ttf")
      |> Tincture.register_ttf_font("Serif", "examples/fonts/LiberationSerif-Regular.ttf")

    sans = pdf.embedded_fonts["Sans"]
    kerns = for letter <- ?a..?z, into: sans.ttf_metrics.gpos_pair_kerns, do: {{letter, ?-}, -200}
    hyphens = put_in(sans, [:ttf_metrics, :gpos_pair_kerns], kerns)

    cmap =
      for {<<ligature::utf8>>, letter} <- @stand_ins, into: sans.ttf_metrics.cmap_by_code do
        {ligature, sans.ttf_metrics.cmap_by_code[letter]}
      end

    ligatures =
      update_in(
        sans.ttf_metrics,
        &%{
          &1
          | cmap_by_code: cmap,
            gsub_ligatures: @ligatures,
            gsub_ligatures_all: @ligatures,
            gsub_substitutions_all: @ligatures,
            gsub_features: ["liga"],
            gsub_scripts: ["latn"]
        }
      )

    fonts = Map.merge(pdf.embedded_fonts, %{"Hyphens" => hyphens, "Ligatures" => ligatures})
    pdf = %{pdf | embedded_fonts: fonts}

    %{pdf: pdf, widths: widths(pdf)}
  end

  describe "every line ends at the margin" do
    for {name, opts} <- [
          {"broken line by line", [line_break: :greedy]},
          {"broken as a whole", [line_break: :optimal]},
          {"hyphenated", [hyphenate: :en_gb]}
        ],
        kerning <- [:off, :gpos],
        tagged? <- [false, true] do
      @opts [kerning: kerning, align: :right] ++ opts
      @tagged? tagged?

      test "in a #{if tagged?, do: "tagged "}paragraph #{name}, kerning: #{inspect(kerning)}",
           context do
        for font <- @fonts do
          lines =
            lines(context, font, @tagged?, fn pdf, rich ->
              Tincture.text_paragraph(pdf, @left, 700, rich, @width, @opts)
            end)

          assert_at_margin(lines, context.pdf, font, @opts)
        end
      end
    end

    for {name, opts} <- [{"", []}, {" with hyphens", [hyphenate: :en_gb]}],
        tagged? <- [false, true] do
      @opts [align: :right] ++ opts
      @tagged? tagged?

      test "in a #{if tagged?, do: "tagged "}Box#{name}", context do
        for font <- @fonts do
          lines =
            lines(context, font, @tagged?, fn pdf, rich ->
              pdf |> Box.flow_text(@left, 700, @width, 600, rich, @opts) |> elem(0)
            end)

          assert_at_margin(lines, context.pdf, font, @opts)
        end
      end
    end

    test "in the body of a Template", context do
      template = Template.new(page_size: {290, 800}, margins: {50, 100, 50, 100})

      for font <- @fonts do
        lines =
          lines(context, font, false, fn pdf, rich ->
            pdf |> Template.render(template, rich, align: :right) |> elem(0)
          end)

        assert_at_margin(lines, context.pdf, font, [])
      end
    end

    test "in justified text, but for the last line, which stays inside", context do
      for font <- @fonts, kerning <- [:off, :gpos], text <- @texts do
        rich = RichText.from_plain(text, font: font, size: @size)
        opts = [align: :justified, kerning: kerning]
        pdf = Tincture.text_paragraph(context.pdf, @left, 700, rich, @width, opts)
        [{_words, _text, last} | others] = pdf |> drawn_lines(context.widths) |> Enum.reverse()

        assert last <= @margin + 0.001, "#{font}, #{kerning}: #{text}"

        # A line of a single word stands at the left.
        for {words, line, right} <- others, words > 1 do
          assert_in_delta right, @margin, 0.001, "#{font}, #{kerning}: #{line}"
        end
      end
    end
  end

  # Through 0.5.12 a word was measured in the font that was asked for, and a
  # ligature as its letters, whatever was drawn.
  describe "with fallback fonts and ligatures" do
    for {name, opts} <- [
          {"fallback fonts", [fallback_fonts: ["Sans"]]},
          {"two fallback fonts", [fallback_fonts: ["Hyphens", "Serif"]]},
          {"Latin ligatures", [shaping: :latin_ligatures]},
          {"GSUB ligatures", [shaping: :gsub_ligatures]},
          {"both", [fallback_fonts: ["Ligatures"], shaping: :gsub_ligatures]}
        ],
        kerning <- [:off, :gpos] do
      @opts [kerning: kerning] ++ opts

      test "every line ends at the margin with #{name}, kerning: #{inspect(kerning)}", context do
        for font <- @fonts,
            tagged? <- [false, true],
            more <- [[], [hyphenate: :en_gb], [bidi: :basic], [line_break: :optimal]] do
          opts = [align: :right] ++ more ++ @opts
          drawn = pieces_of(context, font, opts, tagged?)
          assert length(drawn) > 10

          for {_words, text, right} <- drawn,
              do: assert_in_delta(right, @margin, 0.001, "#{font}, #{inspect(more)}: #{text}")

          # What the check is for has to be in the lines.
          text = Enum.map_join(drawn, &elem(&1, 1))
          ligatures? = "Ligatures" in [font | @opts[:fallback_fonts] || []]
          if @opts[:shaping] && ligatures?, do: assert(text =~ ~r/[ﬀﬁﬂﬃﬄ]/u, font)
          if @opts[:fallback_fonts], do: assert(text =~ "Ω" and text =~ "Ж", font)
        end
      end

      test "justified text stays in its column with #{name}, kerning: #{inspect(kerning)}",
           context do
        for font <- @fonts, text <- mixed(@opts) do
          rich = RichText.from_plain(text, font: font, size: @size)
          opts = [align: :justified] ++ @opts
          pdf = Tincture.text_paragraph(context.pdf, @left, 700, rich, @width, opts)
          [{_words, _text, last} | others] = pdf |> drawn_lines(context.widths) |> Enum.reverse()
          assert last <= @margin + 0.001, "#{font}: #{text}"

          for {words, line, right} <- others, words > 1 do
            assert_in_delta right, @margin, 0.001, "#{font}: #{line}"
          end
        end
      end
    end

    # The worst case: Helvetica has none of the letters, so each had no width, the
    # paragraph was one line, and it ran off the page.
    for {name, text} <- [
          {"Greek", "Αθήνα είναι μεγάλη πόλη"},
          {"Cyrillic", "Договор вступает в силу после подписания"}
        ],
        align <- [:left, :right, :justified],
        line_break <- [:greedy, :optimal] do
      @text String.duplicate(text <> " ", 40)
      @opts [align: align, line_break: line_break]

      test "a long #{name} paragraph in Helvetica breaks into lines, #{align}, #{line_break}",
           %{pdf: pdf, widths: widths} do
        lay_out = fn font, opts ->
          rich = RichText.from_plain(@text, font: font, size: @size)
          Tincture.text_paragraph(pdf, @left, 2000, rich, @width, @opts ++ opts)
        end

        drawn = lay_out.("Helvetica", fallback_fonts: ["Sans"])
        lines = drawn_lines(drawn, widths)
        assert length(lines) > 40

        for {_words, line, right} <- lines, do: assert(right <= @margin + 0.001, line)
        for {:text_at, x, _, _, _} <- texts(drawn), do: assert(x >= @left - 0.001)

        # All of the text is there, in the fallback font.
        assert Enum.map_join(lines, &elem(&1, 1)) == String.replace(@text, " ", "")
        assert Enum.all?(texts(drawn), &match?({:text_at, _, _, _, {"Sans", @size}}, &1))
      end
    end
  end

  # Text with characters that only a fallback font has, where there is one.
  defp mixed(opts) do
    latin = ["office affluent first 1.111,11 fluffy AVATAR efficient information typography ff"]

    if opts[:fallback_fonts],
      do: [
        "Ωmega ΤΥΠΟΣ Total office ΑΥΤΑ. Жук Договор responsibility 1.111,11Ω λόγος",
        "שלום עולם office תודה רבה Total Ω Ж"
        | latin
      ],
      else: latin
  end

  defp pieces_of(%{pdf: pdf, widths: widths}, font, opts, tagged?) do
    for text <- mixed(opts),
        line <-
          pdf
          |> lay_out(
            font,
            String.duplicate(text <> " ", 3),
            tagged?,
            &Tincture.text_paragraph(&1, @left, 700, &2, @width, opts)
          )
          |> drawn_lines(widths),
        do: line
  end

  describe "a single text" do
    test "is as wide as Context.text_width/5 says, with kerning only if asked", context do
      plain = Context.from_pdf(context.pdf)
      kerned = Context.from_pdf(context.pdf, kerning: :gpos)

      for font <- @fonts, text <- @texts do
        width = drawn_width(context.widths, font, text)
        kerning = kerning(context.pdf, font, text)
        assert_in_delta Context.text_width(plain, font, @size, text), width, 0.001
        assert_in_delta Context.text_width(kerned, font, @size, text), width + kerning, 0.001
      end
    end

    test "has the width of its characters in a font known by an AFM file" do
      assert {:ok, %AFM{} = afm} = Tincture.Font.afm("Testface")
      assert AFM.kerning_adjust(afm, "T", "o") == -200
      assert Tincture.Font.text_width("Testface", 10, "To") == 12.0
    end

    test "fills an :auto column, a link and a right-aligned field", context do
      for font <- @fonts, text <- @texts do
        width = drawn_width(context.widths, font, text)

        opts = [font: font, font_size: @size, padding: 4, min_col_width: 1]
        {table, _result} = Table.render(context.pdf, 0, 700, :auto, [[text, "x"]], opts)
        [{:text_at, first, _, _, _}, {:text_at, second, _, _, _}] = texts(table)
        assert_in_delta second - first, width + 8, 0.001

        linked = context.pdf |> Tincture.set_font(font, @size)
        linked = Tincture.text_link(linked, 0, 0, text, "https://example.org")

        assert [%{rect: {left, _, right, _}}] =
                 linked.annotations |> Map.values() |> List.flatten()

        assert_in_delta right - left, width, 0.001

        field =
          Tincture.text_field(context.pdf, 0, 0, 600, 20, "field",
            value: text,
            font: font,
            size: @size,
            align: :right,
            read_only: true
          )

        assert [x] = field_starts(field)
        assert_in_delta x + width, 600, 0.001
      end
    end

    test "is followed by the next piece where it ends, with fallback fonts", context do
      # Helvetica draws the "x", and the font that is given draws the Greek.
      for font <- @embedded, kerning <- [:off, :gpos] do
        text = "ΑΥΤΑ"
        kerned = if kerning == :gpos, do: kerning(context.pdf, font, text), else: 0
        assert kerning(context.pdf, font, text) < 0

        drawn = with_fallback(context.pdf, "Helvetica", text <> "x", font, kerning)
        assert {:text_at, x, _, "x", {"Helvetica", @size}} = List.last(drawn)
        assert_in_delta x, drawn_width(context.widths, font, text) + kerned, 0.001
      end

      # The other way round: Liberation Sans draws the "Ω".
      for font <- Map.keys(@columns), kerning <- [:off, :gpos], text <- @texts, ascii?(text) do
        drawn = with_fallback(context.pdf, font, text <> "Ω", "Sans", kerning)
        assert {:text_at, x, _, "Ω", {"Sans", @size}} = List.last(drawn)
        assert_in_delta x, drawn_width(context.widths, font, text), 0.001
      end
    end
  end

  defp with_fallback(pdf, font, text, fallback, kerning) do
    pdf
    |> Tincture.set_font(font, @size)
    |> Tincture.text_at_with_fallback(0, 0, text, [fallback], kerning: kerning)
    |> texts()
  end

  # The lines of every text, laid out by `fun`: `{words, text, right edge}`.
  defp lines(%{pdf: pdf, widths: widths}, font, tagged?, fun) do
    for text <- @texts, line <- lay_out(pdf, font, text, tagged?, fun) |> drawn_lines(widths) do
      line
    end
  end

  defp lay_out(pdf, font, text, tagged?, fun) do
    rich = RichText.from_plain(text, font: font, size: @size)
    if tagged?, do: Tincture.tag(pdf, :p, &fun.(&1, rich)), else: fun.(pdf, rich)
  end

  defp assert_at_margin(lines, pdf, font, opts) do
    for {_words, text, right} <- lines,
        do: assert_in_delta(right, @margin, 0.001, "#{font}: #{text}")

    # What the check is for has to be in the lines: a kerning that was measured
    # and not drawn, and words that are divided.
    if font != "Courier",
      do: assert(Enum.any?(lines, &(pair_kerning(pdf, font, elem(&1, 1)) != 0)))

    if opts[:hyphenate],
      do: assert(Enum.count(lines, &String.ends_with?(elem(&1, 1), "-")) >= 3, font)
  end

  defp drawn_lines(pdf, widths) do
    pdf
    |> texts()
    |> Enum.group_by(&elem(&1, 2))
    |> Enum.sort_by(&(-elem(&1, 0)))
    |> Enum.map(fn {_y, operations} ->
      pieces =
        for {:text_at, x, _y, text, {font, @size}} <- Enum.sort_by(operations, &elem(&1, 1)),
            do: {x, x + drawn_width(widths, font, text), text}

      # Between two words there is a space, and between two characters of a word
      # at most a kerning.
      gaps =
        pieces
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.count(fn [{_, right, _}, {x, _, _}] -> x - right > 1.5 end)

      {gaps + 1, Enum.map_join(pieces, &elem(&1, 2)), pieces |> List.last() |> elem(1)}
    end)
  end

  defp texts(pdf), do: for({:text_at, _, _, _, _} = operation <- pdf.operations, do: operation)

  defp field_starts(pdf) do
    %{content: operations} = Appearance.build_all(pdf)["field"]
    for {:text_at, x, _, _, _} <- operations, do: x
  end

  defp ascii?(text), do: text == for(<<byte <- text>>, byte < 128, into: "", do: <<byte>>)

  # In points at @size, from the font files.
  defp drawn_width(widths, font, text) do
    text |> String.to_charlist() |> Enum.map(&Map.fetch!(widths[font], &1)) |> Enum.sum()
  end

  defp widths(pdf) do
    adobe =
      for line <- File.stream!(@adobe), "Latin\t" <> row <- [String.trim_trailing(line)] do
        [code, _name | widths] = String.split(row, "\t")
        {String.to_integer(code, 16), Enum.map(widths, &(String.to_integer(&1) * @size / 1000))}
      end

    standard =
      for {font, column} <- @columns, into: %{} do
        {font, Map.new(adobe, fn {code, widths} -> {code, Enum.at(widths, column)} end)}
      end

    for font <- @embedded, into: standard do
      metrics = pdf.embedded_fonts[font].ttf_metrics
      advances = List.to_tuple(metrics.advance_widths)
      last = tuple_size(advances) - 1
      scale = @size / metrics.units_per_em

      {font,
       Map.new(metrics.cmap_by_code, fn {code, glyph} ->
         {code, elem(advances, min(glyph, last)) * scale}
       end)}
    end
  end

  # The kerning that `kerning: :gpos` draws in a text, in points.
  defp kerning(pdf, font, text) do
    if font in @embedded, do: pair_kerning(pdf, font, text), else: 0
  end

  # The kerning in the font's data, drawn or not.
  defp pair_kerning(pdf, font, text) do
    {pairs, units_per_em} =
      if font in @embedded do
        metrics = pdf.embedded_fonts[font].ttf_metrics
        {metrics.gpos_pair_kerns, metrics.units_per_em}
      else
        {:ok, metrics} = Standard.fetch_metrics(font)
        {metrics.kern_by_code, 1000}
      end

    text
    |> String.to_charlist()
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.map(fn [left, right] -> Map.get(pairs, {left, right}, 0) end)
    |> Enum.sum()
    |> Kernel.*(@size / units_per_em)
  end
end
