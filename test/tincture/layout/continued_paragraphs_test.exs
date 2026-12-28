defmodule Tincture.Layout.ContinuedParagraphsTest do
  # Text that goes on from one box to the next goes on as the same paragraphs.
  use ExUnit.Case, async: true

  alias Tincture.Layout.{Box, Template}
  alias Tincture.Typography
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.{Run, Word}

  @words ~w(a of the and report committee considered well-known extraordinarily
            incomprehensibilities it is agreed minutes)
  @options [
    [],
    [justify_max_space_multiplier: 2.0],
    [consecutive_hyphen_penalty: 500, hyphen_penalty: 50, fitness_class_penalty: 30]
  ]

  test "a box holds the lines that the text left over gives by itself" do
    each_case(150, 1, [110, 110, 140, 170], fn text, boxes, opts ->
      {_pdf, result} = Box.flow_across_boxes(Tincture.new(), rich(text), boxes, opts)

      for {{_x, _y, width, height}, box} <- Enum.zip(boxes, result.box_results), reduce: text do
        text ->
          {_pdf, alone} = Box.flow_text(Tincture.new(), 0, 700, width, height, rich(text), opts)

          # Of two ways that cost the same, rounding decides, so with :optimal two
          # lines can change places.
          if opts[:line_break] == :greedy,
            do: assert(lines(alone) == lines(box)),
            else: assert(widths(alone) == widths(box))

          box.spill_text
      end
    end)
  end

  test "no word is lost or drawn twice, also when it is wider than the box or divided" do
    for {seed, hyphenate} <- [{2, false}, {3, :en_gb}] do
      each_case(100, seed, [25, 60, 110], fn text, boxes, opts ->
        opts = [hyphenate: hyphenate] ++ opts
        {_pdf, result} = Box.flow_across_boxes(Tincture.new(), rich(text), boxes, opts)
        drawn = for box <- result.box_results, line <- box.lines, token <- line.tokens, do: token

        assert letters(Enum.map_join(drawn, "", &own_text/1) <> result.spill_text) ==
                 letters(text)
      end)
    end
  end

  test "unusual spaces and characters go on in the next box as they are" do
    :rand.seed(:exsss, {9, 9, 9})

    pieces =
      ["a", "long-word", "considerable", "\u00A0", " ", " ", "\n", "\t"] ++
        ["\u2003", "é", "-", "--", "\u200B", "\u3000", "\r"]

    random =
      for _ <- 1..150,
          do: Enum.map_join(1..Enum.random(1..25), "", fn _ -> Enum.random(pieces) end)

    # Helvetica cannot draw U+2003 and U+3000. Liberation Sans has the first,
    # and here draws with the same glyph the characters it has not.
    sans =
      Tincture.new()
      |> Tincture.register_ttf_font("Sans", "examples/fonts/LiberationSans-Regular.ttf")
      |> update_in([Access.key!(:embedded_fonts), "Sans", :ttf_metrics, :cmap_by_code], fn cmap ->
        for character <- [0x3000, ?\r], into: cmap, do: {character, Map.fetch!(cmap, 0x2003)}
      end)

    texts = ["aa \u00A0 \u00A0 bb \u00A0\n\u00A0\ncc", "", "\n\n a \n \n" | random]
    in_helvetica = Enum.reject(texts, &(&1 =~ ~r/[\x{2003}\x{3000}]/u))
    assert length(in_helvetica) > 20

    for {font, texts} <- [{"Sans", texts}, {"Helvetica", in_helvetica}],
        text <- texts,
        opts <- [[], [line_break: :optimal], [hyphenate: :en_gb]],
        width <- [12, 60] do
      boxes = for _ <- 1..60, do: {0, 700, width, 13}
      rich = RichText.from_plain(text, font: font, size: 10)
      {_pdf, result} = Box.flow_across_boxes(sans, rich, boxes, opts)
      drawn = for box <- result.box_results, line <- box.lines, token <- line.tokens, do: token
      read = Enum.map_join(drawn, "", &own_text/1) <> result.spill_text
      assert letters(read) == letters(text)
    end
  end

  test "a box of another width gets full lines, not the lines of the box before" do
    text = "one two three four five six seven eight nine ten eleven twelve"

    for line_break <- [:greedy, :optimal] do
      {_pdf, result} =
        Box.flow_across_boxes(
          Tincture.new(),
          rich(text),
          [{0, 700, 60, 13}, {0, 600, 400, 40}],
          line_break: line_break
        )

      assert [%{lines: [_first]}, %{lines: [%{text: rest}]}] = result.box_results
      assert String.ends_with?(rest, "eleven twelve")
    end
  end

  test "the text left over has newlines only where the text has them" do
    text = "one two three four five six\nseven eight nine ten"
    boxes = [{0, 700, 60, 13}]
    {_pdf, result} = Box.flow_across_boxes(Tincture.new(), rich(text), boxes)

    assert [%{lines: [line], spill_text: spill}] = result.box_results
    assert result.spill_text == spill
    assert line.text <> " " <> spill == text
  end

  describe "a justified line before a line break" do
    @text "one two three four five six seven eight\nnine ten"

    test "is not stretched, in a paragraph or in a box" do
      for line_break <- [:greedy, :optimal] do
        opts = [align: :justified, line_break: line_break]
        paragraph = Typography.layout_paragraph(rich(@text), 100, opts)
        {_pdf, box} = Box.flow_text(Tincture.new(), 0, 700, 100, 400, rich(@text), opts)

        for lines <- [paragraph, box.lines] do
          stretched = for line <- lines, stretched?(line, 100), do: line.text
          own = Enum.map(lines, & &1.text) -- stretched
          assert [before_break, "nine ten"] = own
          assert String.ends_with?(before_break, "eight")
          assert stretched != []
        end
      end
    end

    test "is stretched at the end of a box, where the paragraph goes on" do
      boxes = [{0, 700, 100, 13}, {0, 600, 100, 400}]

      {_pdf, %{box_results: [%{lines: [last]}, _rest]}} =
        Box.flow_across_boxes(Tincture.new(), rich(@text), boxes, align: :justified)

      assert stretched?(last, 100)
    end
  end

  test "text keeps its styles on every page of a document" do
    runs =
      for i <- 1..60,
          do: %Run{
            text: "word#{i} ",
            font: Enum.at(["Helvetica", "Times-Bold"], rem(i, 2)),
            size: 10
          }

    template = Template.new(page_size: {200, 120}, margins: {10, 10, 10, 10})
    {_pdf, result} = Template.render_document(Tincture.new(), template, RichText.from_runs(runs))

    assert result.pages_used > 1

    drawn =
      for page <- result.page_results,
          box <- page.body_flow.box_results,
          line <- box.lines,
          %Word{} = word <- line.tokens,
          do: {word.text <> " ", word.font}

    assert drawn == Enum.map(runs, &{&1.text, &1.font})
  end

  defp each_case(count, seed, widths, check) do
    :rand.seed(:exsss, {seed, seed, seed})

    for _ <- 1..count do
      text =
        Enum.map_join(1..Enum.random(5..120), "", fn _ ->
          Enum.random(@words) <> Enum.random([" ", " ", " ", " ", "  ", "\n"])
        end)

      boxes = for _ <- 1..30, do: {0, 700, Enum.random(widths), Enum.random([13, 25, 40])}

      opts =
        [
          line_break: Enum.random([:greedy, :optimal]),
          align: Enum.random([:left, :center, :justified])
        ] ++ Enum.random(@options)

      check.(text, boxes, opts)
    end
  end

  defp rich(text), do: RichText.from_plain(text, font: "Helvetica", size: 10)

  # Rounded, since a sum may have been added up from another word.
  defp lines(result) do
    for line <- result.lines ++ result.spill_lines do
      {line.text, round_off(line.x), round_off(line.y),
       Enum.map(line.tokens, &round_off(&1.width))}
    end
  end

  defp widths(result),
    do: Enum.sort(for line <- result.lines ++ result.spill_lines, do: round_off(line.width))

  defp round_off(number), do: Float.round(number * 1.0, 6)

  defp letters(text), do: String.replace(text, ~r/\s/, "")

  defp own_text(%Word{part: %{line_end: :added}, text: text}), do: String.trim_trailing(text, "-")
  defp own_text(token), do: token.text

  defp stretched?(line, width),
    do: abs(Enum.sum(Enum.map(line.tokens, & &1.width)) - width) < 1.0e-6
end
