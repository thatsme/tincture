defmodule Tincture.StandardFontTextTest do
  # Page text in the fonts that are not embedded: the standard 14, and a font
  # known by its AFM file. Through 0.5.10 a text with a character outside ASCII
  # was written as UTF-16, which such a font does not read. What two viewers draw
  # is checked by scripts/standard_font_check.py.
  use ExUnit.Case, async: true

  import Tincture.Test.PDFObjects, only: [decoded: 1]

  alias Tincture.Font
  alias Tincture.Font.{Context, Standard}
  alias Tincture.Layout.{Box, Table, Template}
  alias Tincture.PDF.WinAnsi
  alias Tincture.Typography.RichText

  @sans "examples/fonts/LiberationSans-Regular.ttf"
  @adobe "test/fixtures/standard_fonts/adobe.tsv"
  @columns %{
    "Courier" => 0,
    "Courier-Bold" => 0,
    "Courier-Oblique" => 0,
    "Courier-BoldOblique" => 0,
    "Helvetica" => 1,
    "Helvetica-Oblique" => 1,
    "Helvetica-Bold" => 2,
    "Helvetica-BoldOblique" => 2,
    "Times-Roman" => 3,
    "Times-Bold" => 4,
    "Times-Italic" => 5,
    "Times-BoldItalic" => 6
  }

  describe "widths" do
    test "every WinAnsi character has Adobe's width in each Latin standard font" do
      latin = for ["Latin", code, _name | widths] <- adobe(), do: {code, widths}
      assert MapSet.new(latin, &elem(&1, 0)) == MapSet.new(Map.values(WinAnsi.code_to_unicode()))
      assert Map.keys(@columns) -- Standard.names() == []
      assert Standard.names() -- Map.keys(@columns) == ["Symbol", "ZapfDingbats"]

      for {font, column} <- @columns, {codepoint, widths} <- latin do
        # The soft hyphen has the width of a hyphen, but is not drawn.
        width = if codepoint == 0xAD, do: 0, else: Enum.at(widths, column)

        assert {font, codepoint, Font.text_width(font, 1000, <<codepoint::utf8>>)} ==
                 {font, codepoint, width / 1}
      end
    end

    test "Symbol and ZapfDingbats have Adobe's widths for the codes ASCII reaches" do
      own = for [font, code, _name, width] <- adobe(), do: {font, code, width}
      assert length(own) == 2 * 95

      for {font, code, width} <- own,
          do:
            assert({font, code, Font.text_width(font, 1000, <<code>>)} == {font, code, width / 1})
    end
  end

  describe "text outside ASCII in a Latin standard font" do
    test "is written in WinAnsi, and the font says so" do
      written = "Helvetica" |> page("Größe – 5 €") |> written()

      assert written =~ "(Gr\\366\\337e \\226 5 \\200) Tj"
      assert written =~ "/BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
      refute written =~ "<FEFF"
    end

    test "keeps the control characters that a text in ASCII keeps" do
      assert "Helvetica" |> page("ä\tb\n") |> written() =~ "(\\344\\011b\\012) Tj"
      assert "Helvetica" |> page("a\tb\n") |> written() =~ "(a\\011b\\012) Tj"
    end

    test "is written so when rotated, and in a form XObject" do
      pdf =
        page("Courier", "a")
        |> Tincture.text_at_rotated(50, 600, 30, "é")
        |> Tincture.form_xobject("stamp", 100, 20, fn pdf ->
          pdf |> Tincture.set_font("Times-Roman", 12) |> Tincture.text_at(0, 5, "ü")
        end)
        |> Tincture.place_form_xobject("stamp", 50, 500)

      written = written(pdf)
      assert written =~ "(\\351) Tj"
      assert written =~ "(\\374) Tj"
      assert encodings(written) == [{"Courier", true}, {"Times-Roman", true}]
    end
  end

  describe "the encoding of a font" do
    test "is left out in a document whose text in it is all ASCII, as before" do
      written = "Helvetica" |> page("don't") |> written()
      assert written =~ "/F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
      assert written =~ "(don't) Tj"
    end

    test "is the same on every page and in every form XObject, and each font's own" do
      pdf =
        page("Helvetica", "don't")
        |> Tincture.set_font("Times-Roman", 12)
        |> Tincture.text_at(50, 600, "don't")
        |> Tincture.form_xobject("stamp", 100, 20, fn pdf ->
          pdf |> Tincture.set_font("Helvetica", 12) |> Tincture.text_at(0, 5, "don't")
        end)
        |> Tincture.place_form_xobject("stamp", 50, 500)
        |> Tincture.add_page()

      ascii = [{"Helvetica", false}, {"Times-Roman", false}]
      assert pdf |> written() |> encodings() |> Enum.uniq() |> Enum.sort() == ascii

      # "ä" is on the second page only.
      pdf = pdf |> Tincture.set_font("Helvetica", 12) |> Tincture.text_at(50, 700, "ä")
      found = pdf |> written() |> encodings()
      assert Enum.sort(Enum.uniq(found)) == [{"Helvetica", true}, {"Times-Roman", false}]
      assert Enum.count(found, &(&1 == {"Helvetica", true})) == 3
    end

    test "is not changed on the pages by a field's text" do
      pdf =
        page("Helvetica", "don't")
        |> Tincture.text_field(50, 600, 100, 20, "name", value: "ä", font: "Helvetica")

      assert written(pdf) =~ "/F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
    end
  end

  describe "a character the font cannot draw" do
    test "raises, naming the character, the font and the solution" do
      assert refusal(fn -> page("Helvetica", "10 Ω") end) ==
               ~s[the standard font "Helvetica" cannot draw "Ω" (U+03A9): its encoding is ] <>
                 "WinAnsi. Register a TrueType or OpenType font that has the character, and " <>
                 "draw the text with it."
    end

    test "raises outside ASCII in Symbol and ZapfDingbats, which draw ASCII as before" do
      for font <- ["Symbol", "ZapfDingbats"] do
        assert refusal(fn -> page(font, "Ωä") end) ==
                 ~s[the standard font "#{font}" cannot draw "Ω" (U+03A9), "ä" (U+00E4): it has ] <>
                   "an encoding of its own, reached by ASCII only. Register a TrueType or " <>
                   "OpenType font that has the characters, and draw the text with it."

        written = font |> page("abW") |> written()
        assert written =~ "(abW) Tj"
        assert encodings(written) == [{font, false}]
      end
    end

    test "raises outside ASCII in a font known by its AFM file" do
      message =
        ~s[the font "Testface" cannot draw "ä" (U+00E4): it is known by its AFM file, and ] <>
          "draws ASCII only. Register a TrueType or OpenType font that has the character, " <>
          "and draw the text with it."

      assert refusal(fn -> page("Testface", "Aä") end) == message
      assert "Testface" |> page("AB") |> written() =~ "(AB) Tj"
    end

    test "raises once for a call, with every character, in each function that draws text" do
      rich = RichText.from_plain("one Ω two Я", font: "Helvetica", size: 12)
      pdf = Tincture.set_font(Tincture.new(), "Helvetica", 12)
      text = "one Ω two Я"
      template = Template.new() |> Template.with_header(text)

      for draw <- [
            fn -> Tincture.text_at(pdf, 0, 0, text) end,
            fn -> Tincture.text_at_rotated(pdf, 0, 0, 9, text) end,
            fn -> Tincture.text_at_with_fallback(pdf, 0, 0, text, []) end,
            fn -> Tincture.text_paragraph(pdf, 0, 0, rich, 300) end,
            fn -> Box.flow_text(pdf, 0, 700, 300, 300, rich) end,
            fn -> Table.render(pdf, 0, 700, [100], [[text]]) end,
            fn ->
              Template.render_document(pdf, template, RichText.from_plain("a", font: "Courier"))
            end
          ] do
        assert refusal(draw) =~ ~s[cannot draw "Ω" (U+03A9), "Я" (U+042F): its encoding]
      end
    end

    test "is listed after what an embedded font has no glyph for" do
      runs = [
        %{text: "one ✓", font: "Sans", size: 9},
        %{text: " two Ω", font: "Courier", size: 9}
      ]

      draw = fn -> Tincture.text_paragraph(sans(), 0, 0, RichText.from_runs(runs), 300) end

      assert refusal(draw) =~
               ~r/^font "Sans" has no glyph for "✓".*character\. the standard font "Courier" cannot draw "Ω"/u
    end
  end

  describe "a default-ignorable code point" do
    test "is left out of the text, and has no width" do
      for font <- ["Helvetica", "Symbol", "Testface"],
          character <- ["\u200B", "\u200D", "\uFE0F", "\u2060", "\u00AD"] do
        assert [{:text_at, 50, 700, "AB", {^font, 12}}] =
                 page(font, "A" <> character <> "B").operations

        assert Font.text_width(font, 12, "A" <> character <> "B") ==
                 Font.text_width(font, 12, "AB")
      end
    end

    test "does not separate words of a paragraph, whose soft hyphen is not drawn" do
      rich = RichText.from_plain("co\u00ADoperate now", font: "Helvetica", size: 12)
      operations = Tincture.text_paragraph(Tincture.new(), 50, 700, rich, 300).operations
      texts = for {:text_at, x, _, text, _} <- operations, do: {x, text}

      now =
        50 + Font.text_width("Helvetica", 12, "cooperate") + Font.text_width("Helvetica", 12, " ")

      assert [{50.0, "cooperate"}, {x, "now"}] = texts
      assert_in_delta x, now, 1.0e-6
    end

    test "is left out of a field's appearance and kept in its value" do
      pdf =
        Tincture.text_field(Tincture.new(), 50, 600, 100, 20, "f",
          value: "a\u00ADb",
          font: "Helvetica"
        )

      assert [%{value: "a\u00ADb"}] = pdf.form_fields
      assert written(pdf) =~ "(ab) Tj"
    end
  end

  describe "with fallback fonts" do
    test "a character above U+00FF goes to the fallback font that has it, as before" do
      pdf = sans() |> Tincture.set_font("Helvetica", 12)

      assert [{_, _, _, "5 ", {"Helvetica", 12}}, {_, _, _, "€", {"Sans", 12}}] =
               Tincture.text_at_with_fallback(pdf, 0, 0, "5 €", ["Sans"]).operations

      assert [{_, _, _, "5 €", {"Helvetica", 12}}] =
               Tincture.text_at_with_fallback(pdf, 0, 0, "5 €", []).operations

      assert [{_, _, _, "ä", {"Helvetica", 12}}] =
               Tincture.text_at_with_fallback(pdf, 0, 0, "ä", ["Sans"]).operations
    end

    test "a character outside ASCII in Symbol goes to the fallback font" do
      pdf = sans() |> Tincture.set_font("Symbol", 12)

      assert [{_, _, _, "W", {"Symbol", 12}}, {_, _, _, "ä", {"Sans", 12}}] =
               Tincture.text_at_with_fallback(pdf, 0, 0, "Wä", ["Sans"]).operations
    end
  end

  test "the text measured is the text drawn, without kerning, for every character" do
    context = Context.from_pdf(Tincture.new())

    for {_code, codepoint} <- WinAnsi.code_to_unicode() do
      [{:text_at, _, _, drawn, _}] = page("Times-Roman", <<codepoint::utf8>>).operations

      assert Context.text_width(context, "Times-Roman", 9, <<codepoint::utf8>>) ==
               Context.text_width(context, "Times-Roman", 9, drawn)
    end
  end

  defp page(font, text),
    do: Tincture.new() |> Tincture.set_font(font, 12) |> Tincture.text_at(50, 700, text)

  defp sans, do: Tincture.register_ttf_font(Tincture.new(), "Sans", @sans)

  defp written(pdf), do: pdf |> Tincture.export() |> decoded()

  # {font, whether it has the encoding} for each page font dictionary.
  defp encodings(written) do
    for [_, font, encoding] <-
          Regex.scan(
            ~r"/F\d+ << /Type /Font /Subtype /Type1 /BaseFont /(\S+)( /Encoding /WinAnsiEncoding)? >>",
            written <> " ",
            capture: :all
          )
          |> Enum.map(fn
            [all, font] -> [all, font, ""]
            found -> found
          end),
        do: {font, encoding != ""}
  end

  defp refusal(fun) do
    fun.()
    nil
  rescue
    error in ArgumentError -> Exception.message(error)
  end

  # [set, code point or code, glyph name | widths]
  defp adobe do
    for line <- @adobe |> File.read!() |> String.split("\n", trim: true),
        not String.starts_with?(line, "#") do
      [set, code, name | widths] = String.split(line, "\t")
      [set, String.to_integer(code, 16), name | own_width(widths)]
    end
  end

  defp own_width([width]), do: [String.to_integer(width)]
  defp own_width(widths), do: [Enum.map(widths, &String.to_integer/1)] |> Enum.concat()
end
