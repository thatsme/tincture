defmodule Tincture.PDF.FontStreamsTest do
  @moduledoc """
  Font discovery and subsetting walk a list of content streams, not a list of
  pages. The `*_by_font` collectors take `{stream_key, operations}` pairs, so
  a stream of any kind contributes the fonts and characters it draws.

  The published `FontEmbed.build_embedded_font_objects/3` still takes page
  numbers, and gives the same result as the stream-list version on the
  corresponding `{:page, n}` keys.
  """
  use ExUnit.Case, async: true

  alias Tincture.PDF
  alias Tincture.PDF.FontEmbed
  alias Tincture.Test.MeasurableFont

  # Plain data: no XObject exists yet, but the collectors read only the
  # operations, so the key's kind does not matter to them.
  @streams [
    {{:page, 1}, [{:text_at, 0, 0, "ab", {"Shared", 10}}, :stroke]},
    {{:xobject, "Badge"},
     [
       {:text_at, 0, 0, "Q", {"OnlyInXObject", 10}},
       {:text_at_rotated, 0, 0, 90, "bc", {"Shared", 10}}
     ]},
    {{:page, 2}, [{:text_at, 0, 0, "a", {"Shared", 12}}]}
  ]

  describe "the *_by_font collectors over a stream list that includes an XObject" do
    test "a font used only in the XObject stream is discovered, with its characters" do
      assert FontEmbed.used_char_codes_by_font(@streams)["OnlyInXObject"] == [?Q]
      assert FontEmbed.texts_by_font(@streams)["OnlyInXObject"] == ["Q"]
      assert FontEmbed.unicode_text_by_font(@streams)["OnlyInXObject"] == false
    end

    test "a font used in pages and the XObject is counted once, with every character" do
      used = FontEmbed.used_char_codes_by_font(@streams)

      assert Map.keys(used) |> Enum.sort() == ["OnlyInXObject", "Shared"]
      assert used["Shared"] == [?a, ?b, ?c]
      assert Enum.sort(FontEmbed.texts_by_font(@streams)["Shared"]) == ["a", "ab", "bc"]
    end

    test "dropping the XObject stream drops the font only it used" do
      pages_only = Enum.filter(@streams, &match?({{:page, _}, _}, &1))

      refute Map.has_key?(FontEmbed.used_char_codes_by_font(pages_only), "OnlyInXObject")
      assert FontEmbed.used_char_codes_by_font(pages_only)["Shared"] == [?a, ?b]
    end
  end

  describe "font_usage/1, the one walk behind them" do
    test "finds what the walks for each through 0.5.9 found" do
      :rand.seed(:exsss, {5, 9, 1})

      for _ <- 1..300 do
        streams = random_streams()
        {names, usage} = FontEmbed.font_usage(streams)

        assert names == names_in_059(streams)
        assert FontEmbed.used_char_codes_by_font(streams) == codes_in_059(streams)
        assert FontEmbed.unicode_text_by_font(streams) == unicode_in_059(streams)

        texts = Map.new(FontEmbed.texts_by_font(streams), fn {f, t} -> {f, MapSet.new(t)} end)
        assert Map.new(usage, fn {f, {_, t}} -> {f, MapSet.new(Map.keys(t))} end) == texts
      end
    end

    test "raises for text that is not valid UTF-8, also after text that is not ASCII" do
      for before <- ["a", "é"], bad <- [<<0xFF>>, "ab" <> <<0xFF>>, "é" <> <<0xFF>>] do
        operations = for text <- [before, bad], do: {:text_at, 0, 0, text, {"F", 10}}
        old = assert_raise UnicodeConversionError, fn -> String.to_charlist(bad) end

        assert_raise UnicodeConversionError, old.message, fn ->
          FontEmbed.font_usage([{{:page, 1}, operations}])
        end
      end
    end
  end

  @texts ["", "a", "ab", "b a", "Ab~", "\x7F", "\t", "a\nb", "é", "aé", "漢字", "😀", "a\uFE0F"]

  defp random_streams do
    for page <- 1..:rand.uniform(4) do
      operations =
        for _ <- 1..:rand.uniform(8) do
          font = {Enum.random(["One", "Two", "Three"]), 10}

          case :rand.uniform(4) do
            1 -> :stroke
            2 -> {:text_at_rotated, 0, 0, 90, Enum.random(@texts), font}
            _ -> {:text_at, 0, 0, Enum.random(@texts), font}
          end
        end

      {{:page, page}, operations}
    end
  end

  defp drawn_in(streams) do
    Enum.flat_map(streams, fn {_key, operations} ->
      Enum.flat_map(operations, fn
        {:text_at, _, _, text, {font, _}} -> [{font, text}]
        {:text_at_rotated, _, _, _, text, {font, _}} -> [{font, text}]
        _ -> []
      end)
    end)
  end

  defp names_in_059(streams), do: streams |> drawn_in() |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

  defp characters_in_059(streams) do
    streams
    |> drawn_in()
    |> Enum.group_by(&elem(&1, 0), &String.to_charlist(elem(&1, 1)))
    |> Map.new(fn {font, characters} -> {font, Enum.concat(characters)} end)
  end

  defp unicode_in_059(streams) do
    Map.new(characters_in_059(streams), fn {f, all} -> {f, Enum.any?(all, &(&1 > 127))} end)
  end

  defp codes_in_059(streams) do
    Map.new(characters_in_059(streams), fn {font, all} ->
      if Enum.any?(all, &(&1 > 127)),
        do: {font, []},
        else: {font, all |> Enum.filter(&(&1 >= 32)) |> Enum.uniq() |> Enum.sort()}
    end)
  end

  describe "PDF.stream_keys/1" do
    test "is the page keys, in page order" do
      pdf = Tincture.new() |> Tincture.add_page() |> Tincture.add_page() |> Tincture.set_page(1)
      assert PDF.stream_keys(pdf) == [{:page, 1}, {:page, 2}, {:page, 3}]
    end
  end

  describe "the published build_embedded_font_objects/3" do
    setup do
      path = MeasurableFont.write!()
      on_exit(fn -> File.rm(path) end)

      pdf =
        Tincture.new()
        |> Tincture.register_ttf_font("Measurable", path)
        |> Tincture.set_font("Measurable", 10)
        |> Tincture.text_at(72, 700, "AB")
        |> Tincture.add_page()
        |> Tincture.set_font("Measurable", 10)
        |> Tincture.text_at(72, 700, "B A")

      %{pdf: pdf}
    end

    test "with page numbers, gives what the stream-list version gives on {:page, n}", %{pdf: pdf} do
      by_pages = FontEmbed.build_embedded_font_objects(pdf, PDF.page_numbers(pdf), 7)
      by_streams = FontEmbed.build_embedded_font_objects_for_streams(pdf, PDF.stream_keys(pdf), 7)

      assert by_pages == by_streams
      assert {%{"Measurable" => _ref}, [_ | _], _modes, _next} = by_pages
    end

    test "with a subset of the pages, still agrees", %{pdf: pdf} do
      assert FontEmbed.build_embedded_font_objects(pdf, [2], 7) ==
               FontEmbed.build_embedded_font_objects_for_streams(pdf, [{:page, 2}], 7)
    end
  end
end
