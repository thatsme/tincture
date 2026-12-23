defmodule Tincture.Layout.LayoutOutputTest do
  # Version 0.5.3 made layout faster and may not have changed what it lays out.
  use ExUnit.Case, async: true

  alias Tincture.Test.LayoutCases

  @fixture "test/fixtures/layout/0.5.2.txt"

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

  test "every case is laid out as in 0.5.2, and the cases exercise what they are for" do
    expected = @fixture |> File.read!() |> String.split(["\r\n", "\n"], trim: true)
    assert length(expected) == LayoutCases.count()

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
end
