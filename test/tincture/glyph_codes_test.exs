defmodule Tincture.GlyphCodesTest do
  @moduledoc """
  How a page names the glyphs of an embedded font, and when a font is refused
  (docs/design/0.5.1-glyph-mapping.md and
  docs/design/0.5.2-subsets-and-field-lines.md). scripts/glyph_check.py draws the same
  fonts and looks at the page.
  """
  use ExUnit.Case, async: true

  import Tincture.Test.PDFObjects, only: [decoded: 1, stream!: 2]

  @moduletag :tmp_dir
  @fonts "test/fixtures/fonts"

  defp document(font, text, opts \\ []) do
    path = if String.contains?(font, "/"), do: font, else: Path.join(@fonts, font)

    register =
      if Path.extname(font) == ".otf",
        do: &Tincture.register_otf_font/4,
        else: &Tincture.register_ttf_font/4

    Tincture.new()
    |> register.("Probe", path, opts)
    |> Tincture.set_font("Probe", 12)
    |> Tincture.text_at(50, 700, text)
  end

  defp export(font, text, opts \\ []),
    do: font |> document(text, opts) |> Tincture.export() |> decoded()

  # The font file with some of its tables changed, dropped (nil) or renamed.
  defp changed(dir, font, name, change) do
    <<version::binary-size(4), count::16, _::binary-size(6), rest::binary>> =
      data = File.read!(Path.join(@fonts, font))

    tables =
      for <<tag::binary-size(4), _sum::32, at::32, size::32 <- binary_part(rest, 0, count * 16)>>,
          {tag, table} <- List.wrap(change.(tag, binary_part(data, at, size))),
          do: {tag, table}

    start = 12 + 16 * length(tables)

    {records, _} =
      Enum.map_reduce(tables, start, fn {tag, table}, at ->
        {<<tag::binary, 0::32, at::32, byte_size(table)::32>>, at + byte_size(table)}
      end)

    path = Path.join(dir, name)

    File.write!(path, [
      <<version::binary, length(tables)::16, 0::48>>,
      records,
      Enum.map(tables, &elem(&1, 1))
    ])

    path
  end

  describe "an OpenType font" do
    test "is a CIDFontType0 with its CFF alone, for ASCII text too" do
      for font <- ["name_keyed.otf", "cid_keyed.otf"], text <- ["Hamburg", "é"] do
        pdf = export(font, text)
        assert pdf =~ "/Subtype /CIDFontType0 "
        assert pdf =~ "/Subtype /CIDFontType0C"
        assert pdf =~ "/Encoding /Identity-H"
        refute pdf =~ "/Subtype /OpenType"
        refute pdf =~ "/Subtype /TrueType"
      end
    end

    test "has one code for a character above U+FFFF, and none for a surrogate" do
      pdf = export("cid_keyed.otf", "a\u{20B9F}\u{20BB7}")
      assert pdf =~ "<0061D800D801> Tj"
      assert pdf =~ "<D800> <D842DF9F>"
      assert pdf =~ "<D801> <D842DFB7>"
    end

    test "draws nothing, at no width, for a selector that asks for the usual glyph" do
      assert export("sequences.otf", "\u{845B}\u{E0101}") =~ "/W [33883 [1000] 55296 [0]]"
    end

    test "carries a subset tag exactly when glyphs were left out" do
      assert export("name_keyed.otf", "a") =~ ~r|/BaseFont /[A-Z]{6}\+|
      refute export("name_keyed.otf", "a", subset: :none) =~ ~r|/BaseFont /[A-Z]{6}\+|
    end
  end

  test "a document with no character above U+FFFF keeps its codes" do
    pdf = export("truetype.ttf", "a\u{91CE}")
    assert pdf =~ "<006191CE> Tj"
  end

  describe "a character and its variation selector" do
    # What /CIDToGIDMap and the font program give a code in sequences.ttf.
    defp glyph(exported, code) do
      [_, id] = Regex.run(~r|/CIDToGIDMap (\d+) 0 R|, decoded(exported))
      map = stream!(exported, String.to_integer(id))
      <<_::binary-size(code * 2), glyph::16, _::binary>> = map
      glyph
    end

    defp outline(exported, glyph) do
      [_, id] = Regex.run(~r|/FontFile2 (\d+) 0 R|, decoded(exported))

      {:ok, metrics} =
        exported |> stream!(String.to_integer(id)) |> Tincture.Font.TTF.parse_basic_tables()

      Enum.at(metrics.glyph_offsets, glyph + 1) - Enum.at(metrics.glyph_offsets, glyph)
    end

    test "are one code in the text, and two characters in /ToUnicode" do
      for font <- ["sequences.otf", "sequences.ttf"] do
        pdf = export(font, "\u{845B}\u{845B}\u{E0100}\u{3402}\u{E0102}\u{20BB7}")
        # Characters above U+FFFF first, then the pairs in order.
        assert pdf =~ "<845BD802D801D800> Tj"
        assert pdf =~ "<D800> <D842DFB7>"
        assert pdf =~ "<D801> <3402DB40DD02>"
        assert pdf =~ "<D802> <845BDB40DD00>"
      end
    end

    test "draw the variant, and the character alone its usual glyph, both in the subset" do
      for subset <- [:used_text, :ascii_basic] do
        pdf = document("sequences.ttf", "\u{845B}\u{845B}\u{E0100}", subset: subset)
        metrics = pdf.embedded_fonts["Probe"].ttf_metrics
        exported = Tincture.export(pdf)
        assert glyph(exported, 0x845B) == metrics.cmap_by_code[0x845B]
        assert glyph(exported, 0xD800) == metrics.cmap_non_default_uvs[{0x845B, 0xE0100}]
        assert outline(exported, glyph(exported, 0x845B)) > 0
        assert outline(exported, glyph(exported, 0xD800)) > 0
      end
    end

    test "are one code in a TrueType font when they ask for the usual glyph" do
      pdf = document("sequences.ttf", "\u{845B}\u{E0101}")
      exported = Tincture.export(pdf)
      assert decoded(exported) =~ "<D800> Tj"
      usual = pdf.embedded_fonts["Probe"].ttf_metrics.cmap_by_code[0x845B]
      assert glyph(exported, 0xD800) == usual
    end

    test "count towards the limit of 2,048, which the error says" do
      text = for character <- 0x20000..(0x20000 + 2047), into: "", do: <<character::utf8>>

      pdf =
        "sequences.ttf"
        |> document("b")
        |> mapping_above_ffff(2590)
        |> Tincture.text_at(50, 650, text)

      assert Tincture.export(pdf) =~ "%PDF"

      assert_raise ArgumentError,
                   ~r/draws 2049 different characters above U\+FFFF and variation sequences/,
                   fn ->
                     pdf |> Tincture.text_at(50, 600, "\u{845B}\u{E0100}") |> Tincture.export()
                   end
    end
  end

  test "subset: :ascii_basic holds every glyph the text draws, and ASCII" do
    pdf = document("truetype.ttf", "a\u{65E5}\u{20BB7}", subset: :ascii_basic)
    exported = Tincture.export(pdf)
    cmap = pdf.embedded_fonts["Probe"].ttf_metrics.cmap_by_code

    for character <- [?a, ?Z, 0x65E5, 0x20BB7] do
      assert outline(exported, cmap[character]) > 0
    end

    assert outline(exported, cmap[0x91CE]) == 0
  end

  test "a character with two different variants keeps its usual glyph, and so does all other text" do
    pdf = document("truetype.ttf", "a\u{845B}\u{E0101}\u{845B}\u{E0102}")

    variants = %{{0x845B, 0xE0101} => 5, {0x845B, 0xE0102} => 6}
    metrics = pdf.embedded_fonts["Probe"].ttf_metrics
    pdf = put_in(pdf.embedded_fonts["Probe"].ttf_metrics.cmap_non_default_uvs, variants)

    exported = Tincture.export(pdf)
    [_, id] = Regex.run(~r|/CIDToGIDMap (\d+) 0 R|, decoded(exported))
    map = stream!(exported, String.to_integer(id))

    for character <- [?a, 0x845B] do
      assert <<_::binary-size(character * 2), glyph::16, _::binary>> = map
      assert glyph == metrics.cmap_by_code[character]
    end
  end

  describe "the font of an editable field" do
    defp with_field(pdf, value \\ "") do
      pdf
      |> Tincture.text_field(50, 600, 100, 20, "f", font: "Probe", value: value, full_font: true)
      |> Tincture.export()
    end

    # Every character the font maps, with the glyphs of those above U+FFFF
    # replaced by `count` characters from U+20000 on.
    defp mapping_above_ffff(pdf, count) do
      update_in(pdf.embedded_fonts["Probe"].ttf_metrics.cmap_by_code, fn cmap ->
        cmap
        |> Map.reject(fn {character, _glyph} -> character > 0xFFFF end)
        |> Map.merge(Map.new(0..(count - 1), &{0x20000 + &1, 1 + rem(&1, 5)}))
      end)
    end

    test "is written as page text is, for page text and field alike" do
      pdf = "cid_keyed.otf" |> document("a") |> with_field("\u{20BB7}") |> decoded()
      assert length(Regex.scan(~r|/Subtype /CIDFontType0C|, pdf)) == 1
      refute pdf =~ "/Subtype /OpenType"
      assert pdf =~ "<0061> Tj"
      assert pdf =~ "<D800> Tj"
    end

    test "has no /Identity map, and one code for each character above U+FFFF" do
      pdf = "truetype.ttf" |> document("a\u{20BB7}\u{91CE}") |> with_field() |> decoded()
      refute pdf =~ "/CIDToGIDMap /Identity"
      # What is drawn comes first: U+20B9F, which is lower, is only mapped.
      assert pdf =~ "<0061D80091CE> Tj"
      assert pdf =~ "<D800> <D842DFB7>"
      assert pdf =~ "<D801> <D842DF9F>"
    end

    test "maps characters above U+FFFF while there are codes, those drawn first" do
      for font <- ["cid_keyed.otf", "truetype.ttf"] do
        last = 0x20000 + 2589

        pdf =
          font
          |> document("b")
          |> mapping_above_ffff(2590)
          |> Tincture.text_at(50, 650, <<last::utf8, "a">>)
          |> with_field()
          |> decoded()

        assert pdf =~ "<D8000061> Tj"
        assert pdf =~ "<D800> <D842DE1D>"
        # 2,048 codes: the one drawn, and U+20000 to U+207FE.
        assert pdf =~ "<DF01> <DFFF> <D841DF00>"
        # Characters up to U+FFFF keep their numbers.
        assert pdf =~ ~r|<00[0-6][0-9A-F]> <007E> <00|
      end
    end

    test "is refused only when the document itself draws more than 2,048 of them" do
      text = for character <- 0x20000..(0x20000 + 2048), into: "", do: <<character::utf8>>

      pdf =
        "truetype.ttf"
        |> document("b")
        |> mapping_above_ffff(2590)
        |> Tincture.text_at(50, 650, text)

      assert_raise ArgumentError, ~r/font "Probe" draws 2049 different characters/, fn ->
        with_field(pdf)
      end
    end

    test "keeps a character's usual glyph when only the font, not the text, has a variant of it" do
      pdf = document("truetype.ttf", "\u{845B}")
      usual = pdf.embedded_fonts["Probe"].ttf_metrics.cmap_by_code[0x845B]

      pdf =
        put_in(
          pdf.embedded_fonts["Probe"].ttf_metrics.cmap_non_default_uvs,
          %{{0x845B, 0xE0101} => 5}
        )

      exported = with_field(pdf)
      [_, id] = Regex.run(~r|/CIDToGIDMap (\d+) 0 R|, decoded(exported))
      map = stream!(exported, String.to_integer(id))
      assert <<_::binary-size(0x845B * 2), ^usual::16, _::binary>> = map
    end
  end

  describe "a font that cannot be embedded" do
    test "a variable (CFF2) font is refused at registration", %{tmp_dir: dir} do
      path =
        changed(dir, "name_keyed.otf", "variable.otf", fn
          "CFF ", table -> {"CFF2", table}
          tag, table -> {tag, table}
        end)

      error = assert_raise ArgumentError, fn -> document(path, "a") end
      assert error.message =~ "is a variable (CFF2) font, which PDF cannot embed"
      assert error.message =~ "Register a static .otf or .ttf font of the same family"
    end

    test "an .otf with no outlines is refused at registration", %{tmp_dir: dir} do
      path =
        changed(dir, "name_keyed.otf", "none.otf", fn
          "CFF ", _table -> []
          tag, table -> {tag, table}
        end)

      assert_raise ArgumentError, ~r/has no CFF table/, fn -> document(path, "a") end
    end

    test "a damaged CFF table is refused at export", %{tmp_dir: dir} do
      path =
        changed(dir, "name_keyed.otf", "damaged.otf", fn
          "CFF ", table -> {"CFF ", binary_part(table, 0, div(byte_size(table), 2))}
          tag, table -> {tag, table}
        end)

      assert_raise ArgumentError, ~r/font "Probe" cannot be embedded: the CFF table/, fn ->
        export(path, "a")
      end
    end

    test "a composite glyph with a missing part names the character", %{tmp_dir: dir} do
      # Standard Encoding code 194 (acute) becomes 195 (circumflex), which the
      # font does not have: 194 is written as the bytes 247 86.
      path =
        changed(dir, "composite.otf", "missing.otf", fn
          "CFF ", table ->
            {"CFF ", :binary.replace(table, <<240, 247, 86, 14>>, <<240, 247, 87, 14>>)}

          tag, table ->
            {tag, table}
        end)

      assert_raise ArgumentError, ~r/font "Probe".*its glyph for "é" \(U\+00E9\)/s, fn ->
        export(path, "é")
      end

      assert export(path, "e") =~ "/CIDFontType0C"
    end
  end
end
