defmodule Tincture.Typography.WordsOfTwoStylesTest do
  # Through 0.5.4 a line could end where the style changed, inside a word too.
  use ExUnit.Case, async: true

  alias Tincture.Layout.{Box, Template}
  alias Tincture.Typography
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Run

  @modes [:greedy, :optimal]

  defp run(text, font \\ "Helvetica"), do: %Run{text: text, font: font, size: 11}

  defp contract do
    RichText.from_runs([run("see the "), run("contract", "Helvetica-Bold"), run(", which")])
  end

  defp texts(lines), do: Enum.map(lines, & &1.text)

  test "punctuation stays with a word in another style" do
    for mode <- @modes, align <- [:left, :right, :center, :justified] do
      lines = Typography.layout_paragraph(contract(), 85, line_break: mode, align: align)
      assert texts(lines) == ["see the", "contract, which"]
    end
  end

  test "a word that changes style within it stays whole" do
    rich = RichText.from_runs([run("the "), run("un", "Helvetica-Oblique"), run("believable")])

    for mode <- @modes do
      lines = Typography.layout_paragraph(rich, 65, line_break: mode)
      assert texts(lines) == ["the", "unbelievable"]
    end
  end

  test "in a box, from box to box, on a page and in a drawn paragraph" do
    for mode <- @modes do
      opts = [line_break: mode]

      {_pdf, box} = Box.flow_text(Tincture.new(), 50, 700, 85, 100, contract(), opts)
      assert texts(box.lines) == ["see the", "contract, which"]

      boxes = [{50, 700, 85, 14}, {50, 600, 85, 14}]
      {_pdf, flow} = Box.flow_across_boxes(Tincture.new(), contract(), boxes, opts)
      assert Enum.map(flow.box_results, &texts(&1.lines)) == [["see the"], ["contract, which"]]

      pdf = Tincture.page_size(Tincture.new(), :a4)
      template = Template.new(page_size: :a4, margins: {50, 595 - 50 - 85, 50, 50})
      {pages, _result} = Template.render_document(pdf, template, contract(), opts)
      assert_together(pages)

      assert_together(Tincture.text_paragraph(pdf, 50, 700, contract(), 85, opts))
    end
  end

  # The word and its comma are drawn at the same height, "see" above them.
  defp assert_together(pdf) do
    exported = Tincture.export(pdf, compress: false)

    [see, contract, comma] =
      for text <- ["see", "contract", ","] do
        assert [_, y] =
                 Regex.run(~r/([\d.]+) (?:Td|Tm)\s*\(#{Regex.escape(text)}\) Tj/, exported)

        String.to_float(y)
      end

    assert contract == comma
    assert see > contract
  end

  test "a word wider than the line is still broken where its style changes" do
    rich = RichText.from_runs([run("a "), run("consider", "Helvetica-Bold"), run("able part")])

    for mode <- @modes do
      lines = Typography.layout_paragraph(rich, 50, line_break: mode)
      assert texts(lines) == ["a", "consider", "able part"]
      assert Enum.all?(lines, &(&1.width <= 50))
    end
  end

  test "a word of two styles counts as one for the widow and orphan penalties" do
    # Without the penalty the last line is "contract," alone.
    rich = fn last -> RichText.from_runs([run("aaaa bbbb cccc dddd ") | last]) end
    one = rich.([run("contract,")])
    two = rich.([run("contract"), %Run{run(",") | style: :emphasis}])

    for penalty <- [0, 1_000_000] do
      opts = [line_break: :optimal, widow_penalty: penalty, optimal_cost_model: :quadratic]

      assert texts(Typography.layout_paragraph(two, 105, opts)) ==
               texts(Typography.layout_paragraph(one, 105, opts))
    end

    refute texts(Typography.layout_paragraph(one, 105, line_break: :optimal)) ==
             texts(
               Typography.layout_paragraph(one, 105, line_break: :optimal, widow_penalty: 1.0e6)
             )
  end

  # Every character of Courier is as wide as the others and there is no kerning,
  # so the parts of a word are as wide as the word: 6 points a character at size
  # 10, with nothing to round.
  test "text breaks at the same places in one style and in many" do
    words = [
      "the",
      "layout",
      "contract,",
      "typography.",
      "(considerable)",
      "well-known",
      "a",
      "of"
    ]

    for i <- 1..150, mode <- @modes do
      pick = fn label, list -> Enum.at(list, :erlang.phash2({i, label}, length(list))) end

      text = Enum.map_join(1..60, " ", &pick.({:word, &1}, words))
      width = pick.(:width, [90, 150, 300])

      opts =
        [line_break: mode, align: pick.(:align, [:left, :justified])] ++
          pick.(:more, [
            [],
            [widow_penalty: 200, orphan_penalty: 200, hyphen_penalty: 50],
            [justify_max_space_multiplier: 3.0, justify_min_space_multiplier: 0.8],
            [optimal_cost_model: :quadratic]
          ])

      tagged =
        text
        |> String.graphemes()
        |> Enum.with_index()
        |> Enum.chunk_by(fn {_, at} -> :erlang.phash2({i, div(at, 3)}, 2) end)
        |> Enum.with_index(fn part, n ->
          %Run{
            run(Enum.map_join(part, &elem(&1, 0)), "Courier")
            | size: 10,
              style: Enum.at([nil, :emphasis], rem(n, 2))
          }
        end)

      one =
        Typography.layout_paragraph(
          RichText.from_plain(text, font: "Courier", size: 10),
          width,
          opts
        )

      many = Typography.layout_paragraph(RichText.from_runs(tagged), width, opts)

      assert length(tagged) > 10
      assert texts(many) == texts(one)
    end
  end
end
