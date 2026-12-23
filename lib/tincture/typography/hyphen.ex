defmodule Tincture.Typography.Hyphen do
  @moduledoc """
  TeX hyphenation.

  Splits a word at the points where a line break may fall, using Liang's
  pattern algorithm — the same approach TeX uses, with the same pattern files.

      Hyphen.hyphenate("typography", :en_gb)
      #=> ["ty", "po", "graphy"]

  Supported locales: `:en_gb`, `:da_dk`, `:fi_fi`, `:nb_no`, `:sv_se`. The
  pattern files are bundled under `priv/hyphen/`; see `NOTICE` for their
  provenance.

  Paragraph layout does not call this: `Tincture.Typography` breaks lines at
  spaces, and never inside a word.
  """

  @type locale :: :en_gb | :da_dk | :fi_fi | :nb_no | :sv_se
  @type option :: {:left_min, pos_integer()} | {:right_min, pos_integer()}

  # A word this short is left whole.
  @short 4

  @doc """
  Split a word at the points where it may be hyphenated.

  Returns the word's parts in order; put together, they are the word as it was
  given. A word with no permitted break comes back as a one-element list, as
  does a word of four letters or fewer.

  Each run of letters is hyphenated as a word of its own: "well-known" is two
  words, and punctuation beside a word is not part of it. An accent is part of
  its letter, whether it is one character or two. A letter that the locale's
  patterns do not have, such as "é" in `:en_gb`, gives no break of its own, and
  the rest of the word is hyphenated around it.

  ## Options

    * `:left_min` — the fewest letters allowed before the first break.
      Defaults to `2`.
    * `:right_min` — the fewest letters allowed after the last break.
      Defaults to `2`.

  Pattern files are loaded on first use per locale and cached for the life of
  the VM.
  """
  @spec hyphenate(String.t(), locale(), [option()]) :: [String.t()]
  def hyphenate(word, locale \\ :en_gb, opts \\ []) do
    # Any key but these warns (W11), whatever the word.
    Tincture.Options.warn_unknown(opts, "Tincture.Typography.Hyphen.hyphenate/3", [
      :left_min,
      :right_min
    ])

    do_hyphenate(word, locale, opts)
  end

  defp do_hyphenate(word, _locale, _opts) when not is_binary(word), do: [word]
  defp do_hyphenate(word, _locale, _opts) when byte_size(word) <= @short, do: [word]

  defp do_hyphenate(_word, _locale, opts) when not is_list(opts),
    do: raise(ArgumentError, "hyphen options must be a keyword list")

  defp do_hyphenate(word, locale, opts) do
    left_min = normalize_hyphen_min(Keyword.get(opts, :left_min, 2), :left_min)
    right_min = normalize_hyphen_min(Keyword.get(opts, :right_min, 2), :right_min)
    rules = rules(locale)

    if String.valid?(word) do
      word
      |> String.graphemes()
      |> Enum.chunk_by(&letter?/1)
      |> Enum.map(&hyphenate_run(&1, rules, left_min, right_min))
      |> join_runs()
    else
      [word]
    end
  end

  defp normalize_hyphen_min(value, _field) when is_integer(value) and value > 0, do: value

  defp normalize_hyphen_min(_value, field),
    do: raise(ArgumentError, "#{field} must be a positive integer")

  defp letter?(grapheme), do: String.match?(grapheme, ~r/^\p{L}/u)

  # One run of letters, or of anything else, as its parts.
  defp hyphenate_run([first | _] = run, rules, left_min, right_min) do
    count = length(run)

    if count > @short and letter?(first) do
      run
      |> breaks(rules)
      |> Enum.filter(&(&1 >= left_min and count - &1 >= right_min))
      |> split_at(run)
    else
      [Enum.join(run)]
    end
  end

  # Two runs meet without a break between them.
  defp join_runs(runs) do
    Enum.reduce(runs, fn [first | rest], parts ->
      {before, [last]} = Enum.split(parts, -1)
      before ++ [last <> first | rest]
    end)
  end

  defp split_at(breaks, run) do
    {parts, rest, _from} =
      Enum.reduce(breaks, {[], run, 0}, fn break, {parts, rest, from} ->
        {part, rest} = Enum.split(rest, break - from)
        {[Enum.join(part) | parts], rest, break}
      end)

    Enum.reverse([Enum.join(rest) | parts])
  end

  # How many letters stand before each break, in order.
  defp breaks(run, rules) do
    letters = Enum.map(run, &normal_form/1)

    case rules.exceptions do
      %{^letters => breaks} -> breaks
      _none -> pattern_breaks(letters, rules)
    end
  end

  # As the patterns write a letter: small, and one character with its accent.
  defp normal_form(grapheme), do: grapheme |> String.normalize(:nfc) |> String.downcase()

  # Liang's algorithm. The word stands between two dots. Every pattern found in
  # it puts its numbers between the letters, the highest number at each place
  # stays, and an odd one is a break.
  defp pattern_breaks(letters, rules) do
    ["." | letters ++ ["."]]
    |> suffixes()
    |> Enum.with_index()
    |> Enum.flat_map(fn {suffix, at} -> numbers(suffix, "", at, rules) end)
    |> Enum.reduce(%{}, fn {at, number}, highest ->
      Map.update(highest, at, number, &max(&1, number))
    end)
    # The first letter is at 1, after the dot.
    |> Enum.filter(fn {at, number} -> rem(number, 2) == 1 and at in 2..length(letters)//1 end)
    |> Enum.map(fn {at, _number} -> at - 1 end)
    |> Enum.sort()
  end

  defp suffixes([]), do: []
  defp suffixes([_ | rest] = list), do: [list | suffixes(rest)]

  # The numbers of every pattern that `suffix` begins with. `starts` holds what
  # patterns begin with, so the search ends as soon as none can match.
  defp numbers([letter | rest], prefix, at, rules) do
    prefix = prefix <> letter

    case rules.patterns do
      %{^prefix => numbers} ->
        Enum.map(numbers, fn {from, number} -> {at + from, number} end) ++
          numbers(rest, prefix, at, rules)

      _none ->
        []
    end
  end

  defp numbers([], _prefix, _at, _rules), do: []

  defp rules(locale) do
    key = {__MODULE__, locale}

    case :persistent_term.get(key, :missing) do
      :missing ->
        loaded = locale |> rules_file() |> load_rules()
        :persistent_term.put(key, loaded)
        loaded

      loaded ->
        loaded
    end
  end

  defp rules_file(:en_gb), do: "hyph_en_GB.dic"
  defp rules_file(:da_dk), do: "hyph_da_DK.dic"
  defp rules_file(:fi_fi), do: "hyph_fi_FI.dic"
  defp rules_file(:nb_no), do: "hyph_nb_NO.dic"
  defp rules_file(:sv_se), do: "hyph_sv_SE.dic"

  defp rules_file(locale) do
    raise ArgumentError, "unsupported hyphen locale: #{inspect(locale)}"
  end

  # A file names its encoding, ISO 8859-1 in all of them, on its first line.
  # After it come patterns, with their numbers, and exceptions, words with their
  # hyphens: one to a line or several with spaces between them. `%` starts a
  # comment.
  defp load_rules(file) do
    [_encoding | lines] =
      :tincture
      |> Application.app_dir(["priv/hyphen/", file])
      |> File.read!()
      |> :unicode.characters_to_binary(:latin1)
      |> String.split("\n")

    entries = Enum.flat_map(lines, &(&1 |> String.split("%") |> hd() |> String.split()))
    {patterns, words} = Enum.split_with(entries, &String.match?(&1, ~r/[0-9]/))
    exceptions = Enum.filter(words, &String.contains?(&1, "-"))

    %{
      patterns: Enum.reduce(patterns, %{}, &add_pattern/2),
      exceptions: Map.new(exceptions, &exception/1)
    }
  end

  # What the pattern begins with is kept too, with no numbers of its own.
  defp add_pattern(pattern, patterns) do
    {letters, numbers} = parse_pattern(pattern)

    letters
    |> Enum.scan(&(&2 <> &1))
    |> Enum.reduce(patterns, &Map.put_new(&2, &1, []))
    |> Map.update!(Enum.join(letters), &(numbers ++ &1))
  end

  # "4d3af" is "daf" with 4 before the "d" and 3 after it: [{0, 4}, {1, 3}].
  defp parse_pattern(pattern) do
    {letters, numbers} =
      pattern
      |> String.codepoints()
      |> Enum.reduce({[], []}, fn
        <<digit>>, {letters, numbers} when digit in ?0..?9 ->
          {letters, [{length(letters), digit - ?0} | numbers]}

        letter, {letters, numbers} ->
          {[letter | letters], numbers}
      end)

    {Enum.reverse(letters), numbers}
  end

  defp exception(word) do
    parts =
      word
      |> String.split("-")
      |> Enum.map(fn part -> part |> String.graphemes() |> Enum.map(&normal_form/1) end)

    breaks = parts |> Enum.drop(-1) |> Enum.scan(0, &(length(&1) + &2))
    {Enum.concat(parts), breaks}
  end
end
