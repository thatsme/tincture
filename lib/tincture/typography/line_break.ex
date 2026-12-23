defmodule Tincture.Typography.LineBreak do
  @moduledoc false

  alias Tincture.Font.Context
  alias Tincture.Typography.Hyphen

  @type option ::
          {:hyphenate, boolean()}
          | {:locale, atom()}
          | {:locale_resolver, (String.t() -> atom())}
          | {:hyphen_left_min, pos_integer()}
          | {:hyphen_right_min, pos_integer()}
          | {:context, Context.t()}

  @spec break_text(String.t(), String.t(), number(), number(), [option()]) :: [String.t()]
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def break_text(text, font_name, font_size, max_width, opts \\ [])
      when is_binary(text) and is_binary(font_name) and is_number(font_size) and font_size > 0 and
             is_number(max_width) and max_width > 0 and is_list(opts) do
    # Any key but these warns (W11). The hyphenation keys are read only for a
    # word that does not fit.
    Tincture.Options.warn_unknown(opts, "Tincture.Typography.LineBreak.break_text/5", [
      :context,
      :hyphenate,
      :locale_resolver,
      :locale,
      :hyphen_left_min,
      :hyphen_right_min
    ])

    words = String.split(text, ~r/\s+/, trim: true)
    context = Keyword.get(opts, :context) || Context.new()

    {lines, current} =
      Enum.reduce(words, {[], ""}, fn word, {acc_lines, acc_current} ->
        add_word(word, acc_lines, acc_current, font_name, font_size, max_width, opts, context)
      end)

    # The lines are collected last first.
    Enum.reverse(if current == "", do: lines, else: [current | lines])
  end

  # credo:disable-for-next-line Credo.Check.Refactor.FunctionArity
  defp add_word(word, lines, "", font_name, font_size, max_width, opts, context) do
    case split_word(word, font_name, font_size, max_width, opts, context) do
      [] ->
        {lines, ""}

      parts ->
        [last | full] = Enum.reverse(parts)
        {full ++ lines, last}
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.FunctionArity
  defp add_word(word, lines, current, font_name, font_size, max_width, opts, context) do
    candidate = current <> " " <> word

    if fits?(candidate, font_name, font_size, max_width, context) do
      {lines, candidate}
    else
      add_word(word, [current | lines], "", font_name, font_size, max_width, opts, context)
    end
  end

  defp split_word(word, font_name, font_size, max_width, opts, context) do
    if fits?(word, font_name, font_size, max_width, context) do
      [word]
    else
      if Keyword.get(opts, :hyphenate, true) do
        locale = resolve_locale(word, opts)
        hyphen_opts = hyphen_options(opts)
        split_by_hyphenation(word, font_name, font_size, max_width, locale, hyphen_opts, context)
      else
        hard_split(word, font_name, font_size, max_width, context)
      end
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.FunctionArity
  defp split_by_hyphenation(word, font_name, font_size, max_width, locale, hyphen_opts, context) do
    case Enum.flat_map(after_hyphens(word), &Hyphen.hyphenate(&1, locale, hyphen_opts)) do
      [_whole] ->
        hard_split(word, font_name, font_size, max_width, context)

      [first | rest] ->
        pack_parts(rest, first, [], &fits?(&1, font_name, font_size, max_width, context))
    end
  end

  # A word can also be broken after a hyphen of its own.
  defp after_hyphens(word), do: String.split(word, ~r/(?<=[^-]-)(?=[^-])/u)

  # Fills each line with as many parts as fit with the hyphen that ends it.
  defp pack_parts([], line, lines, _fits?), do: Enum.reverse([line | lines])

  defp pack_parts([part | rest], line, lines, fits?) do
    longer = line <> part
    as_drawn = if rest == [], do: longer, else: end_line(longer)

    if fits?.(as_drawn) do
      pack_parts(rest, longer, lines, fits?)
    else
      pack_parts(rest, part, [end_line(line) | lines], fits?)
    end
  end

  defp end_line(line), do: if(String.ends_with?(line, "-"), do: line, else: line <> "-")

  defp hard_split(word, font_name, font_size, max_width, context) do
    word
    |> String.graphemes()
    |> Enum.reduce({[], ""}, fn grapheme, {parts, current} ->
      candidate = current <> grapheme

      if current == "" or fits?(candidate, font_name, font_size, max_width, context) do
        {parts, candidate}
      else
        {[current | parts], grapheme}
      end
    end)
    |> then(fn {parts, current} ->
      Enum.reverse(if current == "", do: parts, else: [current | parts])
    end)
  end

  defp fits?(string, font_name, font_size, max_width, context) do
    Context.text_width(context, font_name, font_size, string) <= max_width
  end

  defp hyphen_options(opts) do
    []
    |> maybe_put(:left_min, Keyword.get(opts, :hyphen_left_min))
    |> maybe_put(:right_min, Keyword.get(opts, :hyphen_right_min))
  end

  defp resolve_locale(word, opts) do
    case Keyword.get(opts, :locale_resolver) do
      nil ->
        Keyword.get(opts, :locale, :en_gb)

      resolver when is_function(resolver, 1) ->
        resolver.(word)

      _other ->
        raise ArgumentError, "locale_resolver must be a function with arity 1"
    end
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)
end
