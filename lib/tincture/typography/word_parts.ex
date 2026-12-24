defmodule Tincture.Typography.WordParts do
  @moduledoc false

  # Words divided at the end of a line, for Tincture.Typography.
  #
  # A word is the tokens between two spaces, one for each style in it, and the
  # points where it may be divided. A point is a token, a place in its text and
  # what ends the line there: `:added` for a hyphen that is not in the text, or
  # `:own` for one that is.
  #
  # The tokens of a divided word carry its remaining points in `part`, so that a
  # part that goes on to another box is divided where the whole word would be: the
  # patterns depend on where a word begins and ends.

  alias Tincture.Font.Context
  alias Tincture.Typography.Hyphen
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Space
  alias Tincture.Typography.RichText.Word

  @type rule :: %{
          language: Hyphen.locale(),
          mins: [Hyphen.option()],
          context: Context.t()
        }
  @type point :: {token :: non_neg_integer(), at :: pos_integer(), :added | :own}
  @type t :: %{tokens: [Word.t()], points: [point()]}

  # A digit, an address, a path or an identifier: a hyphen added to one of these
  # would be read as part of it.
  @whole ~r/[\d@\/\\_]|[^\s.:][.:][^\s.:]/u

  @spec rule(keyword(), Context.t()) :: rule() | nil
  def rule(opts, %Context{} = context) do
    mins = [
      left_min: Keyword.get(opts, :hyphen_left_min, 2),
      right_min: Keyword.get(opts, :hyphen_right_min, 3)
    ]

    case Keyword.get(opts, :hyphenate, false) do
      off when off in [false, nil] ->
        nil

      language ->
        # Raises for a language or a number that is not one, also when no word of
        # the text is divided.
        _parts = Hyphen.hyphenate("hyphenate", language, mins)
        %{language: language, mins: mins, context: context}
    end
  end

  @spec word([Word.t()], rule()) :: t()
  def word(tokens, rule) do
    points =
      if Enum.any?(tokens, & &1.part),
        do: carried_points(tokens),
        else: tokens |> Enum.map_join(& &1.text) |> places(rule) |> to_points(tokens)

    %{tokens: tokens, points: points}
  end

  defp carried_points(tokens) do
    for {token, index} <- Enum.with_index(tokens),
        %{points: points} <- [token.part],
        {at, line_end} <- points,
        do: {index, at, line_end}
  end

  # The places in the text, counted in bytes from its start.
  defp places(text, rule) do
    if String.match?(text, @whole) do
      []
    else
      {places, _size} =
        text
        |> String.split(~r/(?<=[^-]-)(?=[^-])/u)
        |> Enum.map(&Hyphen.hyphenate(&1, rule.language, rule.mins))
        |> Enum.reduce({[], 0}, fn parts, {places, from} ->
          {added, to} = Enum.map_reduce(parts, from, &{&2 + byte_size(&1), &2 + byte_size(&1)})

          {[
             {to, :own}
             | added |> Enum.drop(-1) |> Enum.map(&{&1, :added}) |> Enum.reverse(places)
           ], to}
        end)

      places |> tl() |> Enum.reverse()
    end
  end

  defp to_points([], _tokens), do: []

  defp to_points(places, tokens) do
    {points, _from} =
      tokens
      |> Enum.with_index()
      |> Enum.flat_map_reduce(0, fn {token, index}, from ->
        to = from + byte_size(token.text)
        {for({at, line_end} <- places, at > from, at <= to, do: {index, at - from, line_end}), to}
      end)

    points
  end

  # The word up to a point, with the hyphen that ends the line, and the rest.
  @spec divide(t(), point(), rule()) :: {t(), t()}
  def divide(%{tokens: tokens, points: points}, {index, at, line_end}, rule) do
    {before, [token | rest]} = tokens |> mark(points) |> Enum.split(index)
    <<head::binary-size(at), tail::binary>> = token.text
    {nearer, further} = around(token.part.points, at)
    hyphen = if line_end == :added, do: "-", else: ""

    head = part(token, head <> hyphen, line_end, nearer, rule)
    tail = if tail != "", do: [part(token, tail, token.part.line_end, further, rule)], else: []

    {carried(before ++ [head]), carried(tail ++ rest)}
  end

  defp around(points, at) do
    {nearer, others} = Enum.split_with(points, fn {point, _line_end} -> point < at end)
    {nearer, for({point, line_end} <- others, point > at, do: {point - at, line_end})}
  end

  defp part(token, text, line_end, points, rule),
    do: measure(%{token | text: text, part: %{line_end: line_end, points: points}}, rule)

  defp carried(tokens), do: %{tokens: tokens, points: carried_points(tokens)}

  defp mark(tokens, points) do
    for {token, index} <- Enum.with_index(tokens) do
      own = for {^index, at, line_end} <- points, do: {at, line_end}
      line_end = if token.part, do: token.part.line_end
      %{token | part: %{line_end: line_end, points: own}}
    end
  end

  defp measure(token, rule) do
    case Context.measure(rule.context, token.font, token.size, token.text) do
      {:ok, width} ->
        %{token | width: width}

      {:unresolved, _estimate} ->
        raise ArgumentError,
              "a word in the embedded font #{inspect(token.font)} cannot be hyphenated without " <>
                "the document it is embedded in. Give layout_paragraph/3 " <>
                "context: Tincture.Font.Context.from_pdf(pdf), or lay the text out through " <>
                "Tincture.text_paragraph/6 or Tincture.Layout.Box.flow_text/7."
    end
  end

  # The part of a word from one of its points to another. Point 0 is its start
  # and the one after the last is its end.
  @spec between(t(), non_neg_integer(), pos_integer(), rule()) :: [Word.t()]
  def between(word, from, to, rule) do
    head =
      if to > length(word.points),
        do: word,
        else: word |> divide(Enum.at(word.points, to - 1), rule) |> elem(0)

    if from == 0,
      do: head.tokens,
      else: (head |> divide(Enum.at(head.points, from - 1), rule) |> elem(1)).tokens
  end

  @spec width([RichText.token()]) :: number()
  def width(tokens), do: Enum.reduce(tokens, 0.0, &(&2 + &1.width))

  # The text of lines, one to a line, with each divided word put together again
  # on the line where it begins.
  @spec join_lines([
          %{:text => String.t(), :tokens => [RichText.token()], optional(any()) => any()}
        ]) ::
          String.t()
  def join_lines(lines) do
    {texts, _divided?} =
      Enum.reduce(lines, {[], false}, fn line, {texts, after_divided?} ->
        line_end = line_end(line)
        text = if line_end == :added, do: String.trim_trailing(line.text, "-"), else: line.text

        {add_text(texts, text, line, after_divided?), line_end != nil}
      end)

    texts |> Enum.reverse() |> Enum.join("\n")
  end

  defp add_text([previous | texts], text, line, true) do
    word = line.tokens |> Enum.take_while(&match?(%Word{}, &1)) |> Enum.map_join(& &1.text)
    size = min(byte_size(word), byte_size(text))
    <<word::binary-size(size), rest::binary>> = text

    case String.trim_leading(rest) do
      "" -> [previous <> word | texts]
      rest -> [rest, previous <> word | texts]
    end
  end

  defp add_text(texts, text, _line, _after_divided?), do: [text | texts]

  defp line_end(line) do
    case List.last(line.tokens) do
      %Word{part: %{line_end: line_end}} -> line_end
      _whole -> nil
    end
  end

  # The tokens in one style. The parts of a word that differed in style become one.
  @spec restyle([RichText.token()], RichText.Run.t()) :: [RichText.token()]
  def restyle(tokens, run) do
    tokens
    |> Enum.chunk_while(
      [],
      fn
        %Word{} = word, [%Word{} | _] = words -> {:cont, [word | words]}
        token, tokens -> {:cont, Enum.reverse(tokens), [token]}
      end,
      &{:cont, Enum.reverse(&1), []}
    )
    |> Enum.flat_map(fn
      [] -> []
      [%Word{} | _] = words -> [words |> one_token() |> in_style(run)]
      [token] -> [in_style(token, run)]
    end)
  end

  defp one_token([word]), do: word

  defp one_token(words) do
    {points, _size} =
      Enum.flat_map_reduce(words, 0, fn word, from ->
        points = if word.part, do: word.part.points, else: []

        {Enum.map(points, fn {at, line_end} -> {from + at, line_end} end),
         from + byte_size(word.text)}
      end)

    last = List.last(words)
    part = if last.part, do: %{line_end: last.part.line_end, points: points}
    %{last | text: Enum.map_join(words, & &1.text), part: part}
  end

  defp in_style(%struct{} = token, run) when struct in [Word, Space],
    do: %{token | font: run.font, size: run.size, style: run.style}

  defp in_style(token, _run), do: token
end
