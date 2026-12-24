defmodule Tincture.Typography.HyphenatedParagraphsTest do
  use ExUnit.Case, async: true

  alias Tincture.Font.Context
  alias Tincture.Layout.{Box, Template}
  alias Tincture.Typography
  alias Tincture.Typography.Hyphen
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.{Run, Space, Word}

  @words %{
    en_gb:
      String.split("the of a considerable typography well-known hyphenation, (paragraph) document
              0.5.6-release https://example.org/hyphenation name@example.org don't
              international text_paragraph layout development. it is"),
    da_dk:
      String.split("og en det typografi afsnittet, udviklingen linjeskift bogstaverne er på"),
    fi_fi: String.split("ja on se typografia kappaleen, kehittäminen kirjaimet rivinvaihto"),
    nb_no: String.split("og en det typografi avsnittet, utviklingen linjeskift bokstavene er på"),
    sv_se:
      String.split("och en det typografi stycket, utvecklingen radbrytning bokstäverna är på")
  }
  @modes [:greedy, :optimal]

  defp pick(list, key), do: Enum.at(list, :erlang.phash2(key, length(list)))

  defp text(language, i, count \\ 50),
    do: Enum.map_join(1..count, " ", &pick(@words[language], {i, &1}))

  defp plain(text, font \\ "Times-Roman"), do: RichText.from_plain(text, font: font, size: 11)
  defp texts(lines), do: Enum.map(lines, & &1.text)

  defp line_end(line) do
    case List.last(line.tokens) do
      %Word{part: %{line_end: line_end}} -> line_end
      _whole -> nil
    end
  end

  # The text of lines with the words put together again.
  defp rejoin(lines) do
    lines
    |> Enum.map_join(fn line ->
      case line_end(line) do
        :added -> String.replace_suffix(line.text, "-", "")
        :own -> line.text
        nil -> line.text <> " "
      end
    end)
    |> String.trim()
  end

  # Where each word of the text was divided: {word, before, line_end}.
  defp divisions(lines) do
    {divisions, _open} =
      Enum.reduce(lines, {[], nil}, fn line, {done, open} ->
        first = line.text |> String.split(" ") |> hd()
        last = line.text |> String.split(" ") |> List.last()
        only? = not String.contains?(line.text, " ")

        body = if line_end(line) == :added, do: String.replace_suffix(last, "-", ""), else: last

        cond do
          open && only? && line_end(line) ->
            {before, ends} = open
            {done, {before ++ [body], ends ++ [line_end(line)]}}

          open ->
            {before, ends} = open
            done = [{before ++ [first], ends} | done]
            {done, line_end(line) && {[body], [line_end(line)]}}

          line_end(line) ->
            {done, {[body], [line_end(line)]}}

          true ->
            {done, nil}
        end
      end)

    divisions
  end

  # What Hyphen gives for the word, and the places after its own hyphens.
  defp allowed(word, language) do
    word
    |> String.split(~r/(?<=[^-]-)(?=[^-])/u)
    |> Enum.flat_map(&Hyphen.hyphenate(&1, language, right_min: 3))
    |> Enum.scan(&(&2 <> &1))
  end

  test "words are divided and nothing is lost, in every language, width and way" do
    for language <- Map.keys(@words),
        mode <- @modes,
        align <- [:left, :right, :center, :justified],
        width <- [45, 90, 160, 300],
        i <- 1..4 do
      text = text(language, i)
      opts = [hyphenate: language, line_break: mode, align: align]
      lines = Typography.layout_paragraph(plain(text), width, opts)
      assert rejoin(lines) == text

      for {parts, _ends} <- divisions(lines) do
        word = Enum.join(parts)
        assert Enum.scan(parts, &(&2 <> &1)) -- allowed(word, language) == []
        refute word =~ ~r/[\d@\/_]/
      end

      # Only what cannot be divided further is wider than the line.
      for line <- lines, line.width > width + 0.001 do
        assert [%Word{} = word] = line.tokens
        assert word.part == nil or word.part.points == []
      end

      if width <= 90, do: assert(Enum.any?(lines, &line_end/1))
    end
  end

  test "each line is as wide as its tokens measure, its hyphen among them" do
    for mode <- @modes, i <- 1..10 do
      opts = [hyphenate: :en_gb, line_break: mode]

      for line <- Typography.layout_paragraph(plain(text(:en_gb, i)), 100, opts) do
        measured = RichText.remeasure(%RichText{tokens: line.tokens}, Context.new()).tokens
        assert line.tokens == measured
        assert_in_delta line.width, measured |> Enum.map(& &1.width) |> Enum.sum(), 0.001
        assert line.text == Enum.map_join(line.tokens, & &1.text)
      end
    end
  end

  test "a word that is not divided stays the token it was" do
    rich = plain(text(:en_gb, 1))

    for mode <- @modes do
      lines = Typography.layout_paragraph(rich, 160, hyphenate: :en_gb, line_break: mode)
      whole = for %{tokens: tokens} <- lines, %Word{part: nil} = word <- tokens, do: word
      assert whole != []
      assert whole -- rich.tokens == []
    end
  end

  test "no hyphen is added after a word's own, and addresses stay whole" do
    lines = fn text, width ->
      texts(Typography.layout_paragraph(plain(text), width, hyphenate: :en_gb))
    end

    assert lines.("a well-known", 35) == ["a well-", "known"]
    assert lines.("considerable", 40) == ["consid-", "erable"]

    for whole <- ~w(https://example.org/considerable considerable@example.org considerable2
                    considerable_text example.considerable) do
      assert lines.(whole, 30) == [whole]
    end
  end

  test "text in one style and in many is divided at the same places" do
    # In Courier the parts of a word are exactly as wide as the word.
    for mode <- @modes, width <- [70, 120, 250], i <- 1..40 do
      # An address in several styles that is wider than the line ends it where the
      # style changes, as without hyphenation.
      text = :en_gb |> text(i, 30) |> String.replace(~r/\S*[\d@\/_]\S*/, "whole")
      penalties = [hyphen_penalty: 100, consecutive_hyphen_penalty: 0]
      opts = [hyphenate: :en_gb, line_break: mode] ++ penalties
      one = Typography.layout_paragraph(plain(text, "Courier"), width, opts)

      runs =
        text
        |> String.graphemes()
        |> Enum.chunk_every(1 + :erlang.phash2({i, width}, 7))
        |> Enum.with_index(fn letters, n ->
          font = Enum.at(["Courier", "Courier-Bold"], rem(n, 2))
          %Run{text: Enum.join(letters), font: font, size: 11}
        end)

      many = Typography.layout_paragraph(RichText.from_runs(runs), width, opts)

      if mode == :greedy do
        assert texts(many) == texts(one)
        assert Enum.map(many, &line_end/1) == Enum.map(one, &line_end/1)
      else
        # Letters of one width make ties, which rounding decides.
        assert_in_delta cost(many, width), cost(one, width), 0.01
      end
    end
  end

  # What :optimal minimises here: the empty part of each line but the last,
  # squared, and 100 for each hyphen.
  defp cost(lines, width) do
    lines
    |> Enum.drop(-1)
    |> Enum.map(fn line ->
      (width - line.width) ** 2 + if(String.ends_with?(line.text, "-"), do: 100, else: 0)
    end)
    |> Enum.sum()
  end

  test "an added hyphen has the style of the letter before it" do
    runs = [
      %Run{text: "con", font: "Helvetica-Bold", size: 11},
      %Run{text: "siderable", size: 11}
    ]

    [first | _] = Typography.layout_paragraph(RichText.from_runs(runs), 30, hyphenate: :en_gb)
    assert [%Word{text: "con-", font: "Helvetica-Bold"}] = first.tokens
  end

  test "the fewest letters before and after a division are the caller's to choose" do
    for {opts, before, rest} <- [
          {[], 2, 3},
          {[hyphen_left_min: 4, hyphen_right_min: 5], 4, 5},
          {[hyphen_right_min: 2], 2, 2}
        ] do
      lines =
        Typography.layout_paragraph(plain(text(:sv_se, 1, 200)), 60, [hyphenate: :sv_se] ++ opts)

      divisions = divisions(lines)
      assert divisions != []

      letters = &(&1 |> String.replace(~r/[^\p{L}]/u, "") |> String.length())
      assert Enum.all?(divisions, fn {parts, _} -> letters.(hd(parts)) >= before end)
      assert Enum.all?(divisions, fn {parts, _} -> letters.(List.last(parts)) >= rest end)
    end
  end

  test "optimal breaking has fewer hyphens and no long runs of them, unless told otherwise" do
    count = fn opts ->
      for i <- 1..40, reduce: {0, 0} do
        {hyphens, runs} ->
          ends =
            plain(text(:en_gb, i, 80))
            |> Typography.layout_paragraph(220, [hyphenate: :en_gb] ++ opts)
            |> Enum.map(&(line_end(&1) == :added))

          long = ends |> Enum.chunk_by(& &1) |> Enum.count(&(hd(&1) and length(&1) > 2))
          {hyphens + Enum.count(ends, & &1), runs + long}
      end
    end

    for align <- [:left, :justified] do
      {optimal, runs} = count.(align: align, line_break: :optimal)
      optimal_opts = [align: align, line_break: :optimal]
      free = [hyphen_penalty: 0, consecutive_hyphen_penalty: 0]
      {free, free_runs} = count.(optimal_opts ++ free)
      {none, _runs} = count.(optimal_opts ++ [hyphen_penalty: 1.0e12])

      assert optimal < free
      assert none < optimal
      assert runs < free_runs / 2
    end
  end

  test "a last line with part of a word counts as a line of one word" do
    widows = fn penalty ->
      opts = [hyphenate: :en_gb, line_break: :optimal, hyphen_penalty: 0, widow_penalty: penalty]

      for i <- 1..200,
          lines = Typography.layout_paragraph(plain(text(:en_gb, i, 20)), 120, opts),
          line_end(Enum.at(lines, -2)) == :added,
          not String.contains?(List.last(lines).text, " "),
          do: i
    end

    assert length(widows.(1.0e6)) < length(widows.(0))
  end

  test "false is off, and a wrong language or number raises whatever the text" do
    rich = plain("a b")
    plain_lines = Typography.layout_paragraph(plain(text(:en_gb, 1)), 90)

    assert plain_lines ==
             Typography.layout_paragraph(plain(text(:en_gb, 1)), 90, hyphenate: false)

    for bad <- [true, :de_de, "en_gb"] do
      assert_raise ArgumentError, ~r/unsupported hyphen locale/, fn ->
        Typography.layout_paragraph(rich, 90, hyphenate: bad)
      end
    end

    for key <- [:hyphen_left_min, :hyphen_right_min] do
      assert_raise ArgumentError, ~r/must be a positive integer/, fn ->
        Typography.layout_paragraph(rich, 90, [{:hyphenate, :en_gb}, {key, 0}])
      end
    end
  end

  describe "an embedded font" do
    setup do
      font = "examples/fonts/LiberationSerif-Regular.ttf"
      pdf = Tincture.register_ttf_font(Tincture.new(), "Serif", font)
      {:ok, pdf: pdf, rich: plain(text(:en_gb, 3), "Serif")}
    end

    test "is measured in the document, or in the context given", %{pdf: pdf, rich: rich} do
      context = Context.from_pdf(pdf)
      measured = RichText.remeasure(rich, context)
      opts = [hyphenate: :en_gb]

      assert_raise ArgumentError, ~r/context: Tincture.Font.Context.from_pdf/, fn ->
        Typography.layout_paragraph(measured, 90, opts)
      end

      lines = Typography.layout_paragraph(measured, 90, [context: context] ++ opts)
      assert Enum.any?(lines, &line_end/1)

      result = Typography.layout_paragraph_with_spill(measured, 90, 3, [context: context] ++ opts)
      assert result.lines ++ result.spill_lines == lines

      {_pdf, box} = Box.flow_text(pdf, 50, 700, 90, 2_000, rich, opts)
      assert texts(box.lines) == texts(lines)
      assert Tincture.export(Tincture.text_paragraph(pdf, 50, 700, rich, 90, opts)) =~ "%PDF"
    end
  end

  describe "from box to box" do
    test "the lines are those of one box, and what is left over is whole words" do
      for language <- Map.keys(@words), mode <- @modes, i <- 1..4 do
        text = text(language, i)
        opts = [hyphenate: language, line_break: mode, line_height: 12]
        rich = plain(text)
        whole = Typography.layout_paragraph(rich, 80, opts)
        boxes = for n <- 1..60, do: {50, 10_000 - 40 * n, 80, 36}
        {_pdf, flow} = Box.flow_across_boxes(Tincture.new(), rich, boxes, opts)
        refute flow.overflow?
        lines = Enum.flat_map(flow.box_results, & &1.lines)
        assert texts(lines) == texts(whole)
        assert Enum.map(lines, &line_end/1) == Enum.map(whole, &line_end/1)

        for boxes_used <- 1..4 do
          {_pdf, part} =
            Box.flow_across_boxes(Tincture.new(), rich, Enum.take(boxes, boxes_used), opts)

          drawn = Enum.flat_map(part.box_results, & &1.lines)
          joined = rejoin(drawn)
          space = if line_end(List.last(drawn)), do: "", else: " "
          assert joined <> space <> String.replace(part.spill_text, "\n", " ") == text
        end
      end
    end

    test "a word goes on where the whole word may be divided, in a box of another width" do
      for mode <- @modes, {first, second} <- [{90, 40}, {60, 45}, {50, 200}], i <- 1..15 do
        text = text(:en_gb, i)
        opts = [hyphenate: :en_gb, line_break: mode, line_height: 12]
        boxes = [{50, 800, first, 60}, {50, 700, second, 9_000}]
        {_pdf, flow} = Box.flow_across_boxes(Tincture.new(), plain(text), boxes, opts)
        lines = Enum.flat_map(flow.box_results, & &1.lines)
        assert rejoin(lines) == text

        for {parts, _ends} <- divisions(lines) do
          assert Enum.scan(parts, &(&2 <> &1)) -- allowed(Enum.join(parts), :en_gb) == []
        end
      end
    end

    test "on pages, where text of several styles goes on in one" do
      runs =
        text(:en_gb, 7, 300)
        |> String.graphemes()
        |> Enum.chunk_every(5)
        |> Enum.with_index(fn letters, n ->
          %Run{
            text: Enum.join(letters),
            font: Enum.at(["Courier", "Courier-Bold"], rem(n, 2)),
            size: 11
          }
        end)

      template = Template.new(page_size: {200, 200}, margins: {50, 50, 50, 50})

      for mode <- @modes do
        {pdf, result} =
          Template.render_document(
            Tincture.new(),
            template,
            RichText.from_runs(runs),
            hyphenate: :en_gb,
            line_break: mode,
            max_pages: 500
          )

        refute result.overflow?
        assert result.pages_used > 3
        # No hyphen but the words' own and the added ones, each before a line's end.
        whole =
          Typography.layout_paragraph(RichText.from_runs(runs), 100,
            hyphenate: :en_gb,
            line_break: mode
          )

        drawn = for {:text_at, _x, y, text, _font} <- all_operations(pdf), do: {y, text}

        assert Enum.map_join(drawn, &elem(&1, 1)) ==
                 whole |> Enum.map_join(& &1.text) |> String.replace(" ", "")
      end
    end
  end

  defp all_operations(pdf) do
    for page <- Enum.sort(Map.keys(pdf.pages)),
        op <- Tincture.PDF.page_operations(pdf, page),
        do: op
  end

  describe "in the file" do
    defp stream(pdf), do: Tincture.export(pdf, compress: false, enforce: false)

    test "an added hyphen of a tagged document reads as a soft one, and others do not" do
      rich = plain("a considerable well-known")
      opts = [hyphenate: :en_gb]
      lines = texts(Typography.layout_paragraph(rich, 45, opts))
      assert lines == ["a consid-", "erable", "well-", "known"]
      soft = "/Span <</ActualText <FEFF00AD>>> BDC"

      paragraph =
        Tincture.tag(
          Tincture.new(),
          :p,
          [],
          &Tincture.text_paragraph(&1, 50, 700, rich, 45, opts)
        )

      document = Tincture.tag(Tincture.new(), :document, [], & &1)
      {box, _result} = Box.flow_text(document, 50, 700, 45, 200, rich, opts)

      for pdf <- [paragraph, box] do
        pdf = stream(pdf)
        assert [_before, hyphen] = String.split(pdf, soft)
        assert [drawn, _after] = String.split(hyphen, "EMC", parts: 2)
        assert drawn =~ "(-) Tj"
        assert pdf =~ "(consid) Tj"
        assert pdf =~ "(well-) Tj"
      end

      untagged = stream(Tincture.text_paragraph(Tincture.new(), 50, 700, rich, 45, opts))
      refute untagged =~ "ActualText"
      assert untagged =~ "(consid-) Tj"
    end

    test "the hyphen drawn by itself stands where it stands in the word, also rotated" do
      rich = plain("considerable")

      for rotate <- [nil, 30, 90] do
        opts = [hyphenate: :en_gb] ++ if(rotate, do: [rotate: rotate], else: [])
        draw = &Tincture.text_paragraph(&1, 50, 700, rich, 45, opts)
        ops = Tincture.new() |> Tincture.tag(:p, [], draw) |> all_operations()
        [{x1, y1, body}, {x2, y2, "-"} | _] = for op <- ops, text = drawn(op), do: text
        width = Context.text_width(Context.new(), "Times-Roman", 11, body)
        assert_in_delta :math.sqrt((x2 - x1) ** 2 + (y2 - y1) ** 2), width, 0.01
        angle = (rotate || 0) * :math.pi() / 180
        assert_in_delta x2 - x1, width * :math.cos(angle), 0.01
      end
    end

    defp drawn({:text_at, x, y, text, _font}), do: {x, y, text}
    defp drawn({:text_at_rotated, x, y, _angle, text, _font}), do: {x, y, text}
    defp drawn(_op), do: nil
  end

  test "spaces of a justified line fill it, with a divided word at its end" do
    for mode <- @modes do
      lines =
        Typography.layout_paragraph(plain(text(:en_gb, 5)), 160,
          hyphenate: :en_gb,
          align: :justified,
          line_break: mode
        )

      divided = Enum.filter(Enum.drop(lines, -1), &line_end/1)
      assert divided != []

      for line <- divided,
          Enum.any?(line.tokens, &match?(%Space{}, &1)),
          do: assert_in_delta(line.width, 160, 0.001)
    end
  end
end
