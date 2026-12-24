defmodule Tincture.Layout.LinePositionTest do
  # Where the lines of a box stand: inside it, each with a height of its own.
  use ExUnit.Case, async: true

  alias Tincture.Layout.{Box, Template}
  alias Tincture.Typography
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Run

  @above 0.8
  @below 0.4

  test "the first baseline is 0.8 of the size of the first line below the top" do
    for size <- [10, 24], opts <- [[], [line_height: 40]] do
      rich = runs([{"one two\n", size}, {"three", 12}])
      {pdf, _result} = Box.flow_text(Tincture.new(), 50, 700, 300, 200, rich, opts)
      assert [{:text_at, 50.0, y, "one", _font} | _] = pdf.operations
      assert_in_delta y, 700 - @above * size, 1.0e-9
    end
  end

  test "a paragraph outside a box has its first baseline at y" do
    pdf = Tincture.text_paragraph(Tincture.new(), 50, 700, runs([{"one", 24}]), 300)
    assert [{:text_at, 50.0, 700.0, "one", _font}] = pdf.operations
  end

  test "a line is as far from the next as the sizes of both ask for" do
    rich = runs([{"small\n", 10}, {"LARGE\n", 24}, {"small\n", 10}, {"small", 10}])

    for lines <- [
          Typography.layout_paragraph(rich, 300),
          elem(Box.flow_text(Tincture.new(), 0, 700, 300, 400, rich), 1).lines
        ] do
      assert [0.0, large, small, last] = Enum.map(lines, & &1.y)
      assert_in_delta large, -(@below * 10 + @above * 24), 1.0e-9
      assert_in_delta small, large - (@below * 24 + @above * 10), 1.0e-9
      assert_in_delta last, small - 12, 1.0e-9
    end

    fixed = Typography.layout_paragraph(rich, 300, line_height: 15)
    assert Enum.map(fixed, & &1.y) == [0.0, -15.0, -30.0, -45.0]
  end

  test "a box holds the lines that fit in it, and not as many as of the largest" do
    rich = runs([{"heading\n", 24} | List.duplicate({"text\n", 10}, 30)])
    {_pdf, result} = Box.flow_text(Tincture.new(), 50, 700, 300, 150, rich)

    # 28.8 for the heading, and 12 for each of ten lines.
    assert length(result.lines) == 11
  end

  test "a box as high as a number of lines of one size holds that number" do
    rich = runs(List.duplicate({"text\n", 12}, 60))

    for count <- 1..50 do
      {_pdf, result} = Box.flow_text(Tincture.new(), 50, 700, 300, count * 14.4 + 0.01, rich)
      assert length(result.lines) == count
    end
  end

  test "no line stands outside its box, and none that would fit is left out" do
    :rand.seed(:exsss, {5, 8, 2})

    for _ <- 1..300 do
      rich =
        runs(
          for i <- 1..Enum.random(3..60),
              do:
                {"w#{i}#{Enum.random([" ", " ", "\n"])}", Enum.random([7, 10, 10, 10, 14.5, 24])}
        )

      boxes = for _ <- 1..6, do: {50, 700, Enum.random([80, 200]), Enum.random([10, 40, 95, 150])}
      {_pdf, result} = Box.flow_across_boxes(Tincture.new(), rich, boxes)

      for {{_x, _y, _width, height}, box} <- Enum.zip(boxes, result.box_results) do
        used = box.lines |> Enum.map(&(1.2 * size(&1))) |> Enum.sum()
        assert used <= height + 1.0e-6

        with [next | _] <- box.spill_lines,
             do: assert(used + 1.2 * size(next) > height - 1.0e-6)

        # The baseline of the last line, and what stands below it.
        with [first | _] <- box.lines do
          last = List.last(box.lines)
          assert @above * size(first) - last.y + @below * size(last) <= height + 1.0e-6
        end
      end
    end
  end

  test "the body of a template ends above its footer, however large that is" do
    for size <- [8, 10, 12, 20, 40] do
      template = Template.new(page_size: :a4) |> Template.with_footer("Page", size: size)
      [{_x, top, _width, height}] = template.body_boxes
      assert top - height >= 50 + 1.8 * size - 1.0e-9
      assert template.footer_height == max(20.0, 1.8 * size)
    end

    assert Template.with_footer(Template.new(), "Page", size: 40, height: 5).footer_height == 5.0
  end

  defp runs(parts),
    do:
      RichText.from_runs(
        for {text, size} <- parts, do: %Run{text: text, font: "Helvetica", size: size}
      )

  defp size(line), do: line.tokens |> Enum.map(& &1.size) |> Enum.max()
end
