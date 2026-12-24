defmodule Tincture.Typography.OptimalJustifiedTest do
  # Through 0.5.5 a line that could be stretched cost nothing, and :optimal broke
  # justified text where :greedy does.
  use ExUnit.Case, async: true

  alias Tincture.Typography
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Space

  @words ~w(a line of text in a narrow column has few spaces so they grow considerably
            when the next word is long and typography depends upon it)

  defp paragraph(i) do
    text =
      Enum.map_join(1..60, " ", fn n ->
        Enum.at(@words, :erlang.phash2({i, n}, length(@words)))
      end)

    RichText.from_plain(text, font: "Times-Roman", size: 11)
  end

  defp lay_out(rich, width, opts),
    do: Typography.layout_paragraph(rich, width, [align: :justified] ++ opts)

  # What a paragraph's spaces are stretched by, as the breaker counts it.
  defp stretch(lines, width) do
    lines
    |> Enum.drop(-1)
    |> Enum.map(fn line ->
      spaces = Enum.count(line.tokens, &match?(%Space{}, &1)) * 2.75

      set =
        line.tokens |> Enum.filter(&match?(%Space{}, &1)) |> Enum.map(& &1.width) |> Enum.sum()

      added = if spaces == 0, do: width - line.width, else: set - spaces
      ratio = added / max(spaces, width / 100)
      ratio * ratio
    end)
    |> Enum.sum()
  end

  test "spaces are stretched less than :greedy stretches them, and never more" do
    better =
      for i <- 1..40, width <- [140, 220, 320] do
        rich = paragraph(i)
        greedy = rich |> lay_out(width, line_break: :greedy) |> stretch(width)
        optimal = rich |> lay_out(width, line_break: :optimal) |> stretch(width)
        assert optimal <= greedy + 1.0e-6
        optimal < greedy - 1.0e-6
      end

    assert Enum.count(better, & &1) > 60
  end

  test "the quadratic model compares justified lines too, with and without a maximum" do
    for opts <- [[], [justify_max_space_multiplier: 20.0]] do
      different =
        Enum.count(1..40, fn i ->
          rich = paragraph(i)
          quadratic = [line_break: :optimal, optimal_cost_model: :quadratic] ++ opts

          Enum.map(lay_out(rich, 220, quadratic), & &1.text) !=
            Enum.map(lay_out(rich, 220, [line_break: :greedy] ++ opts), & &1.text)
        end)

      assert different > 10
    end
  end

  test "a widow penalty still counts beside the cost of the lines" do
    widows = fn opts ->
      Enum.count(1..200, fn i ->
        last = paragraph(i) |> lay_out(320, [line_break: :optimal] ++ opts) |> List.last()
        not String.contains?(last.text, " ")
      end)
    end

    assert widows.(widow_penalty: 150) < widows.([])
  end

  test "a line of one word and lines that shrink have a cost" do
    rich = RichText.from_plain("considerably typographical text", font: "Courier", size: 10)
    assert [_, _ | _] = lines = lay_out(rich, 90, line_break: :optimal)
    assert Enum.map_join(lines, " ", & &1.text) == "considerably typographical text"

    for i <- 1..20 do
      lines =
        paragraph(i) |> lay_out(220, line_break: :optimal, justify_min_space_multiplier: 0.7)

      for line <- Enum.drop(lines, -1), do: assert_in_delta(line.width, 220, 0.01)
    end
  end
end
