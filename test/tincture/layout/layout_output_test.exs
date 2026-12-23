defmodule Tincture.Layout.LayoutOutputTest do
  # Version 0.5.3 made layout faster and may not have changed what it lays out.
  # Version 0.5.5 keeps a word of several styles whole, which changed the six
  # cases in the second file, each with its number. In all of them a line, drawn
  # or left over, had ended inside such a word.
  use ExUnit.Case, async: true

  alias Tincture.Test.LayoutCases

  @fixture "test/fixtures/layout/0.5.2.txt"
  @changed "test/fixtures/layout/0.5.5.txt"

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

    changed_since =
      Map.new(lines(@changed), fn line ->
        [i, fingerprint] = String.split(line, " ", parts: 2)
        {String.to_integer(i), fingerprint}
      end)

    assert map_size(changed_since) == 6
    expected = Enum.with_index(recorded, 1) |> Enum.map(fn {l, i} -> changed_since[i] || l end)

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

  defp lines(file), do: file |> File.read!() |> String.split(["\r\n", "\n"], trim: true)
end
