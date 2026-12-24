defmodule Tincture.Typography do
  @moduledoc """
  Paragraph layout: line breaking and justification.

  This is the part Tincture inherits most directly from Joe Armstrong's
  erlguten, and the reason the library exists rather than wrapping a browser.

  ## Line breaking

  Two strategies, chosen with the `:line_break` option:

    * `:greedy` — fill each line as far as it goes, then break. Fast, and what
      most PDF libraries do.
    * `:optimal` — Knuth-Plass. Considers the paragraph as a whole and
      minimises total badness, so a tight line early on can be relaxed to
      avoid a much worse one later. This is what TeX does, and it is visibly
      better in justified text.

  The optimal breaker models text as boxes, glue and penalties, and scores
  candidate breaks on fitness class, lines that end in a hyphen, and widows and
  orphans — all tunable per call.

  Neither ends a line inside a word, also where the style changes within it or
  between it and the punctuation after it. Only a word wider than the line can
  be broken there.

  ## Hyphenation

  Paragraphs are not hyphenated: a line ends at a space, or after a word that is
  itself written with a hyphen at its end, and never inside a word. The hyphen
  penalties apply to the hyphens in the text as it is given.

  `Tincture.Typography.Hyphen` finds where a word may be broken, with TeX
  patterns for `:en_gb`, `:da_dk`, `:fi_fi`, `:nb_no` and `:sv_se`, for code that
  breaks words itself.

  ## Example

      rich = RichText.from_plain(body, font: "Times-Roman", size: 11)

      Typography.layout_paragraph(rich, 450,
        align: :justified,
        line_break: :optimal,
        widow_penalty: 150,
        orphan_penalty: 150
      )

  Returns positioned `Line` structs. Most callers reach this through
  `Tincture.text_paragraph/6` rather than calling it directly.
  """

  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Break
  alias Tincture.Typography.RichText.Space
  alias Tincture.Typography.RichText.Word

  # The keys layout_paragraph/3 reads; any other warns (W11). The penalties and
  # the cost model are read only when line_break is :optimal.
  @layout_options [
    :align,
    :line_break,
    :justify_max_space_multiplier,
    :justify_min_space_multiplier,
    :line_height,
    :widow_penalty,
    :orphan_penalty,
    :hyphen_penalty,
    :fitness_class_penalty,
    :consecutive_hyphen_penalty,
    :optimal_cost_model
  ]

  @doc false
  @spec layout_options() :: [atom()]
  def layout_options, do: @layout_options

  @type align :: :left | :center | :right | :justified
  @type line_break_mode :: :greedy | :optimal
  @type optimal_cost_model :: :quadratic | :box_glue
  @type option ::
          {:align, align()}
          | {:line_height, number()}
          | {:line_break, line_break_mode()}
          | {:optimal_cost_model, optimal_cost_model()}
          | {:justify_max_space_multiplier, number() | :infinity}
          | {:justify_min_space_multiplier, number()}
          | {:widow_penalty, number()}
          | {:orphan_penalty, number()}
          | {:hyphen_penalty, number()}
          | {:fitness_class_penalty, number()}
          | {:consecutive_hyphen_penalty, number()}

  defmodule Line do
    @moduledoc """
    One laid-out line: its text, its tokens, its measured width and its position.
    """

    @type t :: %__MODULE__{
            text: String.t(),
            tokens: [RichText.token()],
            width: float(),
            x: float(),
            y: float()
          }

    defstruct text: "",
              tokens: [],
              width: 0.0,
              x: 0.0,
              y: 0.0
  end

  defmodule LayoutResult do
    @moduledoc """
    Laid-out lines, plus whatever did not fit within the line limit.
    """

    @type t :: %__MODULE__{
            lines: [Line.t()],
            spill_lines: [Line.t()],
            spill_text: String.t(),
            overflow?: boolean()
          }

    defstruct lines: [],
              spill_lines: [],
              spill_text: "",
              overflow?: false
  end

  # Laying out estimated widths would produce a plausible-looking but wrong
  # paragraph, so an unresolved font is an error here rather than a guess.
  # Embedded fonts are unresolvable until a document is known, which is why
  # `Tincture.text_paragraph/6` re-measures before it gets this far.
  @doc false
  @spec ensure_measured!([String.t()]) :: :ok
  def ensure_measured!(fonts) do
    case fonts do
      [] ->
        :ok

      fonts ->
        raise ArgumentError,
              "unknown font: #{Enum.join(fonts, ", ")}. " <>
                "If these are embedded fonts, lay the text out through " <>
                "Tincture.text_paragraph/6 or Tincture.Layout.Box.flow_text/7, which measure " <>
                "against the document, or re-measure it yourself with " <>
                "RichText.remeasure(rich, Tincture.Font.Context.from_pdf(pdf))."
    end
  end

  @doc """
  Break rich text into lines no wider than `max_width`.

  Returns `Line` structs in reading order. Each line's `x` is its offset for the
  alignment and its `y` is its offset from the first baseline, zero or
  negative, so a caller adds both to its own origin. Nothing is drawn.

  Raises `ArgumentError` if a run's font has no metrics — an embedded font not
  yet measured against a document. `RichText.remeasure/2` resolves that, and
  `Tincture.text_paragraph/6` and `Tincture.Layout.Box.flow_text/7` do it
  automatically.

  ## Options

    * `:align` — `:left` (default), `:center`, `:right` or `:justified`.
    * `:line_height` — fixed distance between baselines. Defaults to 1.2 times
      the largest size on each line.
    * `:line_break` — `:greedy` (default) or `:optimal`. See the module
      documentation.
    * `:justify_max_space_multiplier` — with `:justified`, the most a space may
      stretch, as a multiple of its natural width (at least `1.0`). Defaults to
      `:infinity`.
    * `:justify_min_space_multiplier` — with `:justified`, the least a space
      may shrink to, as a multiple of its natural width (above `0`, at most
      `1.0`). Defaults to `1.0`, which disables shrinking.

  The remaining options apply only to `line_break: :optimal`. Penalties are
  non-negative numbers and default to `0`:

    * `:optimal_cost_model` — `:box_glue` (default) or `:quadratic`.
    * `:widow_penalty` — cost of a paragraph's last line holding a single word.
    * `:orphan_penalty` — cost of a paragraph's first line holding a single
      word when more lines follow.
    * `:hyphen_penalty` — cost of ending a line with a word that ends in a
      hyphen.
    * `:consecutive_hyphen_penalty` — cost of two adjacent lines both ending
      hyphenated.
    * `:fitness_class_penalty` — cost of adjacent lines whose spacing falls in
      fitness classes more than one apart (tight next to loose).
  """
  @spec layout_paragraph(RichText.t(), number(), [option()]) :: [Line.t()]
  def layout_paragraph(%RichText{} = rich, max_width, opts \\ [])
      when is_number(max_width) and max_width > 0 and is_list(opts) do
    Tincture.Options.warn_unknown(
      opts,
      "Tincture.Typography.layout_paragraph/3",
      @layout_options
    )

    rich |> RichText.unmeasured_fonts() |> ensure_measured!()
    settings = line_settings(opts)
    lines = break_lines(rich.tokens, max_width, settings)
    last_index = length(lines) - 1

    lines
    |> Enum.with_index(&align_line(&1, max_width, settings, &2 == last_index))
    |> place_lines(settings)
  end

  # Layout in its steps, for Tincture.Layout.Flow, which keeps the lines that
  # it has already broken: the options read and checked, the lines broken, a
  # line justified, and the lines placed.
  @doc false
  @spec line_settings([option()]) :: map()
  def line_settings(opts) do
    line_break = normalize_line_break(Keyword.get(opts, :line_break, :greedy))

    %{
      align: Keyword.get(opts, :align, :left),
      line_break: line_break,
      line_height: Keyword.get(opts, :line_height),
      tuning: %{
        max_multiplier:
          normalize_justify_max_space_multiplier(
            Keyword.get(opts, :justify_max_space_multiplier, :infinity)
          ),
        min_multiplier:
          normalize_justify_min_space_multiplier(
            Keyword.get(opts, :justify_min_space_multiplier, 1.0)
          )
      },
      penalties: if(line_break == :optimal, do: optimal_penalties(opts))
    }
  end

  @doc false
  @spec break_lines([RichText.token()], number(), map()) :: [Line.t()]
  def break_lines(tokens, max_width, %{line_break: :greedy} = settings),
    do: greedy_lines(tokens, max_width, settings.align, settings.tuning)

  def break_lines(tokens, max_width, %{line_break: :optimal} = settings) do
    tokens
    |> split_paragraph_tokens()
    |> Enum.flat_map(
      &optimal_paragraph_lines(&1, max_width, settings.align, settings.penalties, settings.tuning)
    )
  end

  defp normalize_line_break(:greedy), do: :greedy
  defp normalize_line_break(:optimal), do: :optimal

  defp normalize_line_break(_other),
    do: raise(ArgumentError, "line_break must be :greedy or :optimal")

  defp normalize_justify_max_space_multiplier(value)
       when is_number(value) and value >= 1.0,
       do: value * 1.0

  defp normalize_justify_max_space_multiplier(:infinity), do: :infinity

  defp normalize_justify_max_space_multiplier(_other),
    do: raise(ArgumentError, "justify_max_space_multiplier must be >= 1.0")

  defp normalize_justify_min_space_multiplier(value)
       when is_number(value) and value > 0 and value <= 1.0,
       do: value * 1.0

  defp normalize_justify_min_space_multiplier(_other),
    do: raise(ArgumentError, "justify_min_space_multiplier must be > 0 and <= 1.0")

  # The line being filled: its tokens, last first, and their running totals.
  @empty_line %{tokens: [], width: 0.0, space_count: 0, space_width: 0.0}

  defp greedy_lines(tokens, max_width, align, justify_space_tuning) do
    {lines, current} =
      tokens
      |> words(max_width)
      |> Enum.reduce({[], @empty_line}, fn
        [token], {lines, current} ->
          reduce_token(token, max_width, align, justify_space_tuning, lines, current)

        word, {lines, current} ->
          reduce_word(word, max_width, align, justify_space_tuning, lines, current)
      end)

    current |> emit_line(max_width, align, lines) |> Enum.reverse()
  end

  # The tokens in the groups that no line ends inside. A word that changes
  # style is a token for each part, and one group. Where such a word is wider
  # than the line, each part is a group, so that the line can end between them.
  defp words(tokens, max_width) do
    tokens
    |> Enum.chunk_while([], &chunk_word/2, &{:cont, Enum.reverse(&1), []})
    |> Enum.flat_map(fn
      [] -> []
      [_token] = word -> [word]
      parts -> if line_width(parts) <= max_width, do: [parts], else: Enum.map(parts, &[&1])
    end)
  end

  defp chunk_word(%Word{} = part, [%Word{} | _] = word), do: {:cont, [part | word]}
  defp chunk_word(token, word), do: {:cont, Enum.reverse(word), [token]}

  defp optimal_penalties(opts) do
    %{
      widow: normalize_penalty(Keyword.get(opts, :widow_penalty, 0), :widow_penalty),
      orphan: normalize_penalty(Keyword.get(opts, :orphan_penalty, 0), :orphan_penalty),
      hyphen: normalize_penalty(Keyword.get(opts, :hyphen_penalty, 0), :hyphen_penalty),
      fitness_class:
        normalize_penalty(Keyword.get(opts, :fitness_class_penalty, 0), :fitness_class_penalty),
      consecutive_hyphen:
        normalize_penalty(
          Keyword.get(opts, :consecutive_hyphen_penalty, 0),
          :consecutive_hyphen_penalty
        ),
      cost_model: normalize_optimal_cost_model(Keyword.get(opts, :optimal_cost_model, :box_glue))
    }
  end

  defp normalize_penalty(value, _field) when is_number(value) and value >= 0, do: value * 1.0
  defp normalize_penalty(_value, field), do: raise(ArgumentError, "#{field} must be >= 0")

  defp normalize_optimal_cost_model(:quadratic), do: :quadratic
  defp normalize_optimal_cost_model(:box_glue), do: :box_glue

  defp normalize_optimal_cost_model(_other),
    do: raise(ArgumentError, "optimal_cost_model must be :quadratic or :box_glue")

  # The tokens between line breaks. Two breaks in a row add nothing.
  @doc false
  @spec split_paragraph_tokens([RichText.token()]) :: [[RichText.token()]]
  def split_paragraph_tokens(tokens) do
    {paragraphs_rev, current_rev} =
      Enum.reduce(tokens, {[], []}, fn
        %Break{}, {acc_paragraphs, []} ->
          {acc_paragraphs, []}

        %Break{}, {acc_paragraphs, acc_current} ->
          {[Enum.reverse(acc_current) | acc_paragraphs], []}

        token, {acc_paragraphs, acc_current} ->
          {acc_paragraphs, [token | acc_current]}
      end)

    paragraphs =
      case current_rev do
        [] -> paragraphs_rev
        _ -> [Enum.reverse(current_rev) | paragraphs_rev]
      end

    Enum.reverse(paragraphs)
  end

  defp optimal_paragraph_lines(
         paragraph_tokens,
         max_width,
         align,
         penalties,
         justify_space_tuning
       ) do
    trimmed_paragraph = trim_line_edges(paragraph_tokens)

    cond do
      trimmed_paragraph == [] ->
        []

      has_oversized_non_space_token?(trimmed_paragraph, max_width) ->
        greedy_lines(trimmed_paragraph, max_width, align, justify_space_tuning)

      true ->
        case optimal_spans(trimmed_paragraph, max_width, penalties, align, justify_space_tuning) do
          nil ->
            greedy_lines(trimmed_paragraph, max_width, align, justify_space_tuning)

          spans ->
            Enum.map(spans, fn {start_idx, end_idx} ->
              trimmed_paragraph
              |> Enum.slice(start_idx, end_idx - start_idx)
              |> trim_line_edges()
              |> build_line(max_width, align)
            end)
        end
    end
  end

  defp optimal_spans(tokens, max_width, penalties, align, justify_space_tuning) do
    line_index = build_line_index(tokens, max_width)
    n = line_index.n
    fitness_classes = [:none, 0, 1, 2, 3]
    hyphen_states = [false, true]

    base_costs =
      Enum.reduce(fitness_classes, %{}, fn cls, acc ->
        Enum.reduce(hyphen_states, acc, fn prev_hyphen, acc2 ->
          Map.put(acc2, {n, cls, prev_hyphen}, 0.0)
        end)
      end)

    {costs, next_break} =
      Enum.reduce((n - 1)..0//-1, {base_costs, %{}}, fn idx, {cost_acc, next_acc} ->
        start_idx = skip_leading_spaces_index(line_index, idx)

        # The same for every state, so found once.
        candidates =
          if start_idx == idx,
            do:
              line_candidates(
                line_index,
                idx,
                cost_acc,
                max_width,
                align,
                penalties,
                justify_space_tuning
              ),
            else: []

        Enum.reduce(fitness_classes, {cost_acc, next_acc}, fn prev_cls, {cost_acc2, next_acc2} ->
          Enum.reduce(hyphen_states, {cost_acc2, next_acc2}, fn prev_hyphen,
                                                                {cost_acc3, next_acc3} ->
            cond do
              start_idx >= n ->
                {
                  Map.put(cost_acc3, {idx, prev_cls, prev_hyphen}, 0.0),
                  Map.put(next_acc3, {idx, prev_cls, prev_hyphen}, {n, :none, false})
                }

              start_idx > idx ->
                {
                  Map.put(
                    cost_acc3,
                    {idx, prev_cls, prev_hyphen},
                    Map.get(cost_acc3, {start_idx, prev_cls, prev_hyphen}, :infinity)
                  ),
                  Map.put(
                    next_acc3,
                    {idx, prev_cls, prev_hyphen},
                    Map.get(next_acc3, {start_idx, prev_cls, prev_hyphen})
                  )
                }

              true ->
                {best_cost, best_next_idx, best_line_cls, best_line_hyphen} =
                  Enum.reduce(candidates, {:infinity, nil, nil, nil}, fn candidate,
                                                                         {acc_cost, acc_next,
                                                                          acc_cls, acc_hyphen} ->
                    transition_penalty =
                      if prev_cls != :none and abs(prev_cls - candidate.line_cls) > 1,
                        do: penalties.fitness_class,
                        else: 0.0

                    consecutive_hyphen_penalty =
                      if prev_hyphen and candidate.line_hyphen,
                        do: penalties.consecutive_hyphen,
                        else: 0.0

                    total_cost =
                      candidate.base_penalty +
                        candidate.remaining_cost +
                        transition_penalty +
                        consecutive_hyphen_penalty

                    cond do
                      acc_cost == :infinity or total_cost < acc_cost ->
                        {total_cost, candidate.next_idx, candidate.line_cls,
                         candidate.line_hyphen}

                      total_cost == acc_cost and is_integer(acc_next) and
                          candidate.next_idx > acc_next ->
                        {total_cost, candidate.next_idx, candidate.line_cls,
                         candidate.line_hyphen}

                      true ->
                        {acc_cost, acc_next, acc_cls, acc_hyphen}
                    end
                  end)

                {
                  Map.put(cost_acc3, {idx, prev_cls, prev_hyphen}, best_cost),
                  Map.put(
                    next_acc3,
                    {idx, prev_cls, prev_hyphen},
                    {best_next_idx, best_line_cls, best_line_hyphen}
                  )
                }
            end
          end)
        end)
      end)

    _ = costs
    build_spans(line_index, next_break, 0, :none, false, [])
  end

  # credo:disable-for-next-line /^Elixir\.Credo\.Check\.Refactor\.(FunctionArity|CyclomaticComplexity|Nesting)$/
  defp line_candidates(
         %{n: n} = line_index,
         start_idx,
         costs,
         max_width,
         align,
         penalties,
         justify_space_tuning
       ) do
    line_index
    |> possible_line_ends(start_idx, max_width)
    |> Enum.reduce([], fn end_idx, acc ->
      trimmed_end_idx = trim_trailing_spaces_index(line_index, start_idx, end_idx)

      if trimmed_end_idx <= start_idx do
        acc
      else
        width = range_width(line_index, start_idx, trimmed_end_idx)
        line_hyphen = line_ends_with_hyphen_index?(line_index, trimmed_end_idx)
        next_idx = skip_leading_spaces_index(line_index, end_idx)
        last_line? = next_idx >= n

        space_count = range_space_count(line_index, start_idx, trimmed_end_idx)

        space_total_width =
          range_space_width(line_index, start_idx, trimmed_end_idx)

        adjustment =
          line_adjustment_from_space_stats(
            width,
            max_width,
            align,
            justify_space_tuning,
            last_line?,
            space_count,
            space_total_width
          )

        if adjustment.fits? do
          adjusted_width = adjustment.adjusted_width
          line_cls = line_fitness_class(adjusted_width, max_width)

          case line_break_cost_from_space_stats(
                 width,
                 adjusted_width,
                 max_width,
                 align,
                 last_line?,
                 justify_space_tuning,
                 penalties.cost_model,
                 space_count,
                 space_total_width
               ) do
            :infeasible ->
              acc

            line_cost ->
              remaining_cost =
                Map.get(costs, {next_idx, line_cls, line_hyphen}, :infinity)

              if remaining_cost == :infinity do
                acc
              else
                token_count =
                  range_non_space_count(line_index, start_idx, trimmed_end_idx)

                base_penalty =
                  line_cost +
                    if(next_idx >= n and start_idx > 0 and token_count == 1,
                      do: penalties.widow,
                      else: 0.0
                    ) +
                    if(start_idx == 0 and next_idx < n and token_count == 1,
                      do: penalties.orphan,
                      else: 0.0
                    ) +
                    if next_idx < n and line_hyphen,
                      do: penalties.hyphen,
                      else: 0.0

                [
                  %{
                    next_idx: next_idx,
                    line_cls: line_cls,
                    line_hyphen: line_hyphen,
                    base_penalty: base_penalty,
                    remaining_cost: remaining_cost
                  }
                  | acc
                ]
              end
          end
        else
          acc
        end
      end
    end)
  end

  # Where a line from `start_idx` can end. A line cannot be narrower than its
  # words, so the search stops once they alone are wider than the line. The
  # point to spare is far above any rounding, so no end that fits is missed.
  defp possible_line_ends(%{n: n, widths_add_up?: false} = line_index, start_idx, _max_width),
    do: Enum.reject((start_idx + 1)..n//1, &inside_word?(line_index, &1))

  defp possible_line_ends(%{n: n} = line_index, start_idx, max_width) do
    (start_idx + 1)..n//1
    |> Enum.take_while(fn end_idx ->
      range_width(line_index, start_idx, end_idx) -
        range_space_width(line_index, start_idx, end_idx) <= max_width + 1.0
    end)
    |> Enum.reject(&inside_word?(line_index, &1))
  end

  defp inside_word?(%{n: n}, n), do: false
  defp inside_word?(%{inside_word: inside_word}, idx), do: elem(inside_word, idx)

  defp build_line_index(tokens, max_width) do
    n = length(tokens)

    # Whether each token goes on with the word of the token before it.
    inside_word =
      tokens
      |> words(max_width)
      |> Enum.flat_map(fn [_first | rest] -> [false | Enum.map(rest, fn _part -> true end)] end)

    {prefix_width_rev, prefix_space_count_rev, prefix_space_width_rev, prefix_non_space_count_rev,
     hyphen_flags_rev, _width, _space_count, _space_width, _non_space_count} =
      Enum.zip_reduce(
        tokens,
        inside_word,
        {[0.0], [0], [0.0], [0], [], 0.0, 0, 0.0, 0},
        fn token,
           inside_word?,
           {prefix_width_acc, prefix_space_count_acc, prefix_space_width_acc,
            prefix_non_space_count_acc, hyphen_flags_acc, width_acc, space_count_acc,
            space_width_acc, non_space_count_acc} ->
          token_width = token.width
          is_space = match?(%Space{}, token)

          next_width = width_acc + token_width
          next_space_count = if is_space, do: space_count_acc + 1, else: space_count_acc
          next_space_width = if is_space, do: space_width_acc + token_width, else: space_width_acc

          next_non_space_count =
            if is_space or inside_word?, do: non_space_count_acc, else: non_space_count_acc + 1

          hyphen? =
            case token do
              %Space{} -> false
              _ -> token |> Map.get(:text, "") |> String.ends_with?("-")
            end

          {[next_width | prefix_width_acc], [next_space_count | prefix_space_count_acc],
           [next_space_width | prefix_space_width_acc],
           [next_non_space_count | prefix_non_space_count_acc], [hyphen? | hyphen_flags_acc],
           next_width, next_space_count, next_space_width, next_non_space_count}
        end
      )

    prefix_width = prefix_width_rev |> Enum.reverse() |> List.to_tuple()
    prefix_space_count = prefix_space_count_rev |> Enum.reverse() |> List.to_tuple()
    prefix_space_width = prefix_space_width_rev |> Enum.reverse() |> List.to_tuple()
    prefix_non_space_count = prefix_non_space_count_rev |> Enum.reverse() |> List.to_tuple()
    hyphen_flags = hyphen_flags_rev |> Enum.reverse() |> List.to_tuple()

    prev_non_space_before =
      tokens
      |> Enum.with_index()
      |> Enum.reduce({[-1], -1}, fn {token, idx}, {acc, last_non_space} ->
        next_last_non_space = if match?(%Space{}, token), do: last_non_space, else: idx
        {[next_last_non_space | acc], next_last_non_space}
      end)
      |> elem(0)
      |> Enum.reverse()
      |> List.to_tuple()

    next_non_space =
      tokens
      |> Enum.with_index()
      |> Enum.reverse()
      |> Enum.reduce({[n], n}, fn {token, idx}, {acc, next_non_space_idx} ->
        next_idx = if match?(%Space{}, token), do: next_non_space_idx, else: idx
        {[next_idx | acc], next_idx}
      end)
      |> elem(0)
      |> List.to_tuple()

    %{
      n: n,
      widths_add_up?: Enum.all?(tokens, &(&1.width >= 0)),
      prefix_width: prefix_width,
      prefix_space_count: prefix_space_count,
      prefix_space_width: prefix_space_width,
      prefix_non_space_count: prefix_non_space_count,
      prev_non_space_before: prev_non_space_before,
      next_non_space: next_non_space,
      inside_word: List.to_tuple(inside_word),
      hyphen_flags: hyphen_flags
    }
  end

  defp skip_leading_spaces_index(%{next_non_space: next_non_space, n: n}, idx)
       when is_integer(idx) and idx >= 0 and idx <= n do
    elem(next_non_space, idx)
  end

  defp trim_trailing_spaces_index(
         %{prev_non_space_before: prev_non_space_before},
         start_idx,
         end_idx
       ) do
    last_non_space = elem(prev_non_space_before, end_idx)
    if last_non_space < start_idx, do: start_idx, else: last_non_space + 1
  end

  defp line_ends_with_hyphen_index?(%{hyphen_flags: hyphen_flags}, trimmed_end_idx)
       when is_integer(trimmed_end_idx) and trimmed_end_idx > 0 do
    elem(hyphen_flags, trimmed_end_idx - 1)
  end

  defp range_width(%{prefix_width: prefix_width}, start_idx, end_idx) do
    elem(prefix_width, end_idx) - elem(prefix_width, start_idx)
  end

  defp range_space_count(%{prefix_space_count: prefix_space_count}, start_idx, end_idx) do
    elem(prefix_space_count, end_idx) - elem(prefix_space_count, start_idx)
  end

  defp range_space_width(%{prefix_space_width: prefix_space_width}, start_idx, end_idx) do
    elem(prefix_space_width, end_idx) - elem(prefix_space_width, start_idx)
  end

  defp range_non_space_count(
         %{prefix_non_space_count: prefix_non_space_count},
         start_idx,
         end_idx
       ) do
    elem(prefix_non_space_count, end_idx) - elem(prefix_non_space_count, start_idx)
  end

  defp build_spans(line_index, next_break, idx, prev_cls, prev_hyphen, spans_acc) do
    start_idx = skip_leading_spaces_index(line_index, idx)

    if start_idx >= line_index.n do
      Enum.reverse(spans_acc)
    else
      case Map.get(next_break, {start_idx, prev_cls, prev_hyphen}) do
        nil ->
          nil

        {end_idx, line_cls, line_hyphen} when is_integer(end_idx) and end_idx > start_idx ->
          build_spans(line_index, next_break, end_idx, line_cls, line_hyphen, [
            {start_idx, end_idx} | spans_acc
          ])

        _ ->
          nil
      end
    end
  end

  defp has_oversized_non_space_token?(tokens, max_width) do
    Enum.any?(tokens, fn token ->
      not match?(%Space{}, token) and token.width > max_width
    end)
  end

  defp line_fitness_class(width, max_width) when max_width > 0 do
    ratio = (max_width - width) / max_width

    cond do
      ratio < 0.08 -> 0
      ratio < 0.18 -> 1
      ratio < 0.32 -> 2
      true -> 3
    end
  end

  @doc """
  Lay out a paragraph as `layout_paragraph/3` does, keeping at most `max_lines`.

  The paragraph is broken as a whole and then split, so the kept lines are the
  same lines the full layout would produce. Returns a `LayoutResult` with the
  kept `lines`, the remaining `spill_lines`, their text joined by newlines in
  `spill_text`, and `overflow?` set when anything was left over.

  Takes the same options as `layout_paragraph/3`.
  """
  @spec layout_paragraph_with_spill(RichText.t(), number(), pos_integer(), [option()]) ::
          LayoutResult.t()
  def layout_paragraph_with_spill(%RichText{} = rich, max_width, max_lines, opts \\ [])
      when is_number(max_width) and max_width > 0 and is_integer(max_lines) and max_lines > 0 and
             is_list(opts) do
    Tincture.Options.warn_unknown(
      opts,
      "Tincture.Typography.layout_paragraph_with_spill/4",
      @layout_options
    )

    lines = layout_paragraph(rich, max_width, Tincture.Options.known(opts, @layout_options))
    {visible, spill} = Enum.split(lines, max_lines)

    %LayoutResult{
      lines: visible,
      spill_lines: spill,
      spill_text: Enum.map_join(spill, "\n", & &1.text),
      overflow?: spill != []
    }
  end

  defp reduce_token(%Break{}, max_width, align, _tuning, lines, current) do
    {emit_line(current, max_width, align, lines), @empty_line}
  end

  # Skip leading spaces on a new line.
  defp reduce_token(%Space{}, _max_width, _align, _tuning, lines, %{tokens: []} = current) do
    {lines, current}
  end

  defp reduce_token(token, max_width, align, tuning, lines, current) do
    candidate = add_to_line(current, token)

    cond do
      current.tokens == [] and token.width > max_width ->
        # Keep oversized tokens on their own line to preserve content.
        {[build_line([token], max_width, align) | lines], @empty_line}

      line_can_fit?(candidate, max_width, align, tuning) ->
        {lines, candidate}

      true ->
        lines = emit_line(current, max_width, align, lines)

        case token do
          %Space{} -> {lines, @empty_line}
          _ -> {lines, add_to_line(@empty_line, token)}
        end
    end
  end

  # A word of several tokens, which is no wider than a line.
  defp reduce_word(word, max_width, align, tuning, lines, current) do
    candidate = Enum.reduce(word, current, &add_to_line(&2, &1))

    if line_can_fit?(candidate, max_width, align, tuning) do
      {lines, candidate}
    else
      {emit_line(current, max_width, align, lines),
       Enum.reduce(word, @empty_line, &add_to_line(&2, &1))}
    end
  end

  defp add_to_line(line, %Space{} = space) do
    %{
      tokens: [space | line.tokens],
      width: line.width + space.width,
      space_count: line.space_count + 1,
      space_width: line.space_width + space.width
    }
  end

  defp add_to_line(line, token) do
    %{line | tokens: [token | line.tokens], width: line.width + token.width}
  end

  defp emit_line(%{tokens: tokens}, max_width, align, lines) do
    case Enum.drop_while(tokens, &match?(%Space{}, &1)) do
      [] -> lines
      trimmed -> [trimmed |> Enum.reverse() |> build_line(max_width, align) | lines]
    end
  end

  defp trim_trailing_spaces(tokens) do
    tokens
    |> Enum.reverse()
    |> Enum.drop_while(&match?(%Space{}, &1))
    |> Enum.reverse()
  end

  defp trim_line_edges(tokens) do
    tokens
    |> Enum.drop_while(&match?(%Space{}, &1))
    |> trim_trailing_spaces()
  end

  defp build_line(tokens, max_width, align) do
    width = line_width(tokens)

    text =
      Enum.map_join(tokens, "", & &1.text)

    %Line{
      text: text,
      tokens: tokens,
      width: width,
      x: line_x(width, max_width, align)
    }
  end

  defp line_width(tokens) do
    Enum.reduce(tokens, 0.0, fn token, acc -> acc + token.width end)
  end

  defp line_x(_width, _max_width, :left), do: 0.0
  defp line_x(_width, _max_width, :justified), do: 0.0
  defp line_x(width, max_width, :center), do: max((max_width - width) / 2, 0.0)
  defp line_x(width, max_width, :right), do: max(max_width - width, 0.0)
  defp line_x(_width, _max_width, _), do: 0.0

  @doc false
  @spec align_line(Line.t(), number(), map(), boolean()) :: Line.t()
  def align_line(%Line{} = line, max_width, %{align: :justified, tuning: tuning}, last?) do
    space_count = Enum.count(line.tokens, &match?(%Space{}, &1))

    if space_count > 0 do
      adjustment = line_adjustment(line.tokens, line.width, max_width, :justified, tuning, last?)
      applied_delta = adjustment.adjusted_width - line.width
      delta_per_space = applied_delta / space_count

      adjusted_tokens =
        Enum.map(line.tokens, fn
          %Space{} = space -> %{space | width: space.width + delta_per_space}
          token -> token
        end)

      %{line | tokens: adjusted_tokens, width: line.width + applied_delta, x: 0.0}
    else
      line
    end
  end

  def align_line(%Line{} = line, _max_width, _settings, _last?), do: line

  defp line_can_fit?(line, max_width, align, tuning) do
    line_adjustment_from_space_stats(
      line.width,
      max_width,
      align,
      tuning,
      false,
      line.space_count,
      line.space_width
    ).fits?
  end

  defp line_adjustment(tokens, width, max_width, align, justify_space_tuning, last_line?) do
    {space_count, space_total_width} = line_space_stats(tokens)

    line_adjustment_from_space_stats(
      width,
      max_width,
      align,
      justify_space_tuning,
      last_line?,
      space_count,
      space_total_width
    )
  end

  defp line_adjustment_from_space_stats(
         width,
         max_width,
         align,
         _justify_space_tuning,
         _last_line?,
         space_count,
         _space_total_width
       )
       when align != :justified or space_count == 0 do
    %{fits?: width <= max_width, adjusted_width: width}
  end

  defp line_adjustment_from_space_stats(
         width,
         max_width,
         :justified,
         justify_space_tuning,
         last_line?,
         _space_count,
         space_total_width
       ) do
    max_stretch = max_space_stretch(justify_space_tuning, last_line?, space_total_width)
    max_shrink = space_total_width * (1.0 - justify_space_tuning.min_multiplier)
    min_width = width - max_shrink
    fits? = width <= max_width or min_width <= max_width

    adjusted_width =
      if fits? do
        requested_delta = max_width - width
        width + applied_space_delta(requested_delta, max_stretch, max_shrink)
      else
        width
      end

    %{fits?: fits?, adjusted_width: adjusted_width}
  end

  defp max_space_stretch(_justify_space_tuning, true, _space_total_width), do: 0.0

  defp max_space_stretch(%{max_multiplier: :infinity}, _last_line?, _space_total_width),
    do: :infinity

  defp max_space_stretch(%{max_multiplier: multiplier}, _last_line?, space_total_width),
    do: space_total_width * (multiplier - 1.0)

  defp applied_space_delta(requested_delta, max_stretch, _max_shrink) when requested_delta >= 0 do
    case max_stretch do
      :infinity -> requested_delta
      stretch when is_number(stretch) -> min(requested_delta, max(stretch, 0.0))
    end
  end

  defp applied_space_delta(requested_delta, _max_stretch, max_shrink) when requested_delta < 0 do
    -min(-requested_delta, max(max_shrink, 0.0))
  end

  defp line_break_cost_from_space_stats(
         _natural_width,
         _adjusted_width,
         _max_width,
         _align,
         true,
         _justify_space_tuning,
         _cost_model,
         _space_count,
         _space_total_width
       ),
       do: 0.0

  # A justified line is stretched to its full width, so what is left of it says
  # nothing. It costs what its spaces have to give.
  defp line_break_cost_from_space_stats(
         natural_width,
         _adjusted_width,
         max_width,
         :justified,
         false,
         _justify_space_tuning,
         :quadratic,
         _space_count,
         _space_total_width
       ) do
    slack = max_width - natural_width
    slack * slack
  end

  defp line_break_cost_from_space_stats(
         _natural_width,
         adjusted_width,
         max_width,
         _align,
         false,
         _justify_space_tuning,
         :quadratic,
         _space_count,
         _space_total_width
       ) do
    slack = max_width - adjusted_width
    slack * slack
  end

  # With no maximum there is no part of it to take, so the stretch is measured
  # against the spaces themselves. The scale leaves room for the penalties.
  defp line_break_cost_from_space_stats(
         natural_width,
         _adjusted_width,
         max_width,
         :justified,
         false,
         %{max_multiplier: :infinity, min_multiplier: min_multiplier},
         :box_glue,
         _space_count,
         space_total_width
       ) do
    delta = max_width - natural_width

    ratio =
      if delta >= 0,
        do: delta / max(space_total_width, max_width / 100),
        else: delta / (space_total_width * (1.0 - min_multiplier))

    100.0 * ratio * ratio
  end

  defp line_break_cost_from_space_stats(
         natural_width,
         adjusted_width,
         max_width,
         :justified,
         false,
         justify_space_tuning,
         :box_glue,
         space_count,
         space_total_width
       ) do
    case justified_ratio_from_space_stats(
           natural_width,
           adjusted_width,
           max_width,
           justify_space_tuning,
           space_count,
           space_total_width
         ) do
      :infeasible ->
        :infeasible

      ratio ->
        badness = min(10_000.0, 100.0 * :math.pow(abs(ratio), 3))
        badness * badness
    end
  end

  defp line_break_cost_from_space_stats(
         _natural_width,
         adjusted_width,
         max_width,
         _align,
         false,
         _justify_space_tuning,
         :box_glue,
         _space_count,
         _space_total_width
       ) do
    slack = max_width - adjusted_width
    slack * slack
  end

  defp justified_ratio_from_space_stats(
         natural_width,
         adjusted_width,
         max_width,
         justify_space_tuning,
         space_count,
         space_total_width
       ) do
    epsilon = 1.0e-6

    if space_count == 0 do
      if abs(adjusted_width - max_width) <= epsilon, do: 0.0, else: :infeasible
    else
      requested_delta = max_width - natural_width

      cond do
        requested_delta > 0 ->
          max_stretch = space_total_width * (justify_space_tuning.max_multiplier - 1.0)

          if max_stretch <= epsilon do
            :infeasible
          else
            ratio = requested_delta / max_stretch
            if ratio <= 1.0 + epsilon, do: ratio, else: :infeasible
          end

        requested_delta < 0 ->
          max_shrink = space_total_width * (1.0 - justify_space_tuning.min_multiplier)

          if max_shrink <= epsilon do
            :infeasible
          else
            ratio = requested_delta / max_shrink
            if abs(ratio) <= 1.0 + epsilon, do: ratio, else: :infeasible
          end

        true ->
          0.0
      end
    end
  end

  defp line_space_stats(tokens) do
    Enum.reduce(tokens, {0, 0.0}, fn
      %Space{} = space, {count, acc} -> {count + 1, acc + space.width}
      _token, acc -> acc
    end)
  end

  @doc false
  @spec place_lines([Line.t()], map()) :: [Line.t()]
  def place_lines(lines, settings) do
    case settings.line_height do
      value when is_number(value) and value > 0 ->
        Enum.with_index(lines)
        |> Enum.map(fn {%Line{} = line, idx} ->
          %{line | y: -(idx * value * 1.0)}
        end)

      _ ->
        {positioned, _cursor} =
          Enum.reduce(lines, {[], 0.0}, fn %Line{} = line, {acc, y_cursor} ->
            height = default_line_height(line)
            {[%{line | y: y_cursor} | acc], y_cursor - height}
          end)

        Enum.reverse(positioned)
    end
  end

  defp default_line_height(%Line{} = line) do
    max_size =
      line.tokens
      |> Enum.reduce(0, fn token, acc ->
        case token do
          %Break{} -> acc
          %{} -> max(acc, Map.get(token, :size, 0))
        end
      end)

    fallback_size = if max_size > 0, do: max_size, else: 12
    fallback_size * 1.2
  end
end
