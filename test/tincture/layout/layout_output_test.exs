defmodule Tincture.Layout.LayoutOutputTest do
  # Version 0.5.3 made layout faster and may not have changed what it lays out.
  # Version 0.5.5 keeps a word of several styles whole, which changed the six
  # cases in the second file, each with its number. In all of them a line, drawn
  # or left over, had ended inside such a word. Version 0.5.6 gives a stretched
  # line a cost, which changed the cases in the third file. Version 0.5.7 turns a
  # rotated paragraph as a whole, which changed the cases in the fourth. Version
  # 0.5.8 corrects where lines stand and how text goes on from box to box, which
  # changed those in the fifth: nearly all, since the first line of a box moved.
  # Version 0.5.11 measures a no-break space in the standard fonts, which had no
  # width: the cases in the sixth. Version 0.5.12 measures text without kerning
  # unless it is drawn: the cases in the seventh.
  use ExUnit.Case, async: true

  alias Tincture.Font.Standard
  alias Tincture.Test.LayoutCases

  @fixture "test/fixtures/layout/0.5.2.txt"
  @changed %{
    "test/fixtures/layout/0.5.5.txt" => 6,
    "test/fixtures/layout/0.5.6.txt" => 9,
    "test/fixtures/layout/0.5.7.txt" => 114,
    "test/fixtures/layout/0.5.8.txt" => 238,
    "test/fixtures/layout/0.5.11.txt" => 7,
    "test/fixtures/layout/0.5.12.txt" => 209
  }

  @exercised MapSet.new([
               :left,
               :center,
               :right,
               :justified,
               :greedy,
               :optimal,
               {:columns, 1},
               {:columns, 2},
               {:columns, 3},
               :mixed_styles,
               :blank,
               :two_boxes,
               :box_of_another_width,
               :box_overflow,
               :many_pages,
               :document_overflow
             ])

  test "every case is laid out as recorded, and the cases exercise what they are for" do
    recorded = lines(@fixture)
    assert length(recorded) == LayoutCases.count()

    for {file, count} <- @changed, do: assert(map_size(changed_cases(file)) == count)
    expected = recorded_until("0.5.12")

    pdf = LayoutCases.document()

    results =
      1..LayoutCases.count()
      |> Task.async_stream(&LayoutCases.run(pdf, &1), timeout: 60_000)
      |> Enum.map(fn {:ok, result} -> result end)

    changed =
      for {{_exercised, now}, before, i} <- Enum.zip([results, expected, 1..LayoutCases.count()]),
          now != before,
          do: {i, before, now}

    assert changed == []

    exercised = results |> Enum.flat_map(&elem(&1, 0)) |> MapSet.new()
    assert exercised == @exercised
  end

  test "0.5.6 changed only justified text broken by :optimal, at a cost that was zero" do
    for {i, _fingerprint} <- changed_cases("test/fixtures/layout/0.5.6.txt") do
      opts = LayoutCases.options_of(i)
      assert {opts[:align], opts[:line_break]} == {:justified, :optimal}

      assert opts[:optimal_cost_model] == :quadratic or
               opts[:justify_max_space_multiplier] == nil
    end
  end

  test "0.5.7 changed only the drawing of rotated paragraphs, and of all but single words" do
    before = recorded_until("0.5.6")
    changed = changed_cases("test/fixtures/layout/0.5.7.txt")

    for {i, fingerprint} <- changed do
      assert LayoutCases.rotated?(i)
      {was, [drawn_before]} = before |> Enum.at(i - 1) |> String.split(" ") |> Enum.split(-1)
      {now, [drawn_now]} = fingerprint |> String.split(" ") |> Enum.split(-1)
      assert was == now
      assert drawn_before != drawn_now
    end

    # A single word that begins at the point it is turned about was right before.
    for i <- 1..LayoutCases.count(), LayoutCases.rotated?(i), not is_map_key(changed, i) do
      assert [_word] = i |> LayoutCases.text_of() |> String.split()
    end
  end

  test "0.5.8 changed a paragraph by itself only at line breaks and between sizes" do
    before = recorded_until("0.5.7")

    for {i, fingerprint} <- changed_cases("test/fixtures/layout/0.5.8.txt") do
      [tokens, paragraph, _boxed, _flow, _paged, _pages, drawn] = String.split(fingerprint, " ")
      [tokens_before, paragraph_before | _] = was = before |> Enum.at(i - 1) |> String.split(" ")

      assert tokens == tokens_before

      if {paragraph, drawn} != {paragraph_before, List.last(was)} do
        opts = LayoutCases.options_of(i)
        breaks? = i |> LayoutCases.text_of() |> String.trim() |> String.contains?("\n")
        sizes? = length(LayoutCases.sizes_of(i)) > 1

        assert (opts[:align] == :justified and breaks?) or
                 (opts[:line_height] == nil and sizes?)
      end
    end
  end

  test "0.5.11 changed exactly the cases with a character whose width was wrong" do
    # Of the characters outside ASCII in the cases, "é" and "ï" were measured
    # right, and so was a no-break space in an embedded font.
    changed = changed_cases("test/fixtures/layout/0.5.11.txt") |> Map.keys() |> Enum.sort()

    with_no_break_space =
      for i <- 1..LayoutCases.count(), LayoutCases.text_of(i) =~ "\u00A0", do: i

    assert changed == with_no_break_space
  end

  test "0.5.12 changed exactly the cases with a kerning inside a word" do
    changed = changed_cases("test/fixtures/layout/0.5.12.txt") |> Map.keys() |> Enum.sort()
    pdf = LayoutCases.document()

    kerned =
      for i <- 1..LayoutCases.count(),
          Enum.any?(LayoutCases.words_of(i), &kerned?(pdf, &1)),
          do: i

    assert changed == kerned
  end

  defp kerned?(pdf, {font, text}) do
    pairs =
      case pdf.embedded_fonts[font] do
        nil -> font |> Standard.fetch_metrics() |> elem(1) |> Map.fetch!(:kern_by_code)
        %{ttf_metrics: metrics} -> metrics.gpos_pair_kerns
      end

    text
    |> String.to_charlist()
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.any?(fn [left, right] -> Map.get(pairs, {left, right}, 0) != 0 end)
  end

  # What every case gives in `version`: as in 0.5.2, but for what changed since.
  defp recorded_until(version) do
    changed =
      for file <- @changed |> Map.keys() |> Enum.sort_by(&version_of/1, Version),
          Version.compare(version_of(file), version) != :gt,
          reduce: %{},
          do: (cases -> Map.merge(cases, changed_cases(file)))

    lines(@fixture) |> Enum.with_index(1) |> Enum.map(fn {line, i} -> changed[i] || line end)
  end

  defp version_of(file), do: Path.basename(file, ".txt")

  defp changed_cases(file) do
    Map.new(lines(file), fn line ->
      [i, fingerprint] = String.split(line, " ", parts: 2)
      {String.to_integer(i), fingerprint}
    end)
  end

  defp lines(file), do: file |> File.read!() |> String.split(["\r\n", "\n"], trim: true)
end
