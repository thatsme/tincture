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
  orphans — all tunable per call. In justified text it compares how far the
  spaces of each line are stretched.

  Without hyphenation, neither ends a line inside a word, also where the style
  changes within it or between it and the punctuation after it. Only a word wider
  than the line can be broken there.

  ## Paragraphs

  A line break in the text, `"\\n"`, ends a paragraph. Its last line is not
  stretched in justified text. Line breaks that follow each other count as one, so
  an empty line between two paragraphs is not drawn.

  ## Hyphenation

  With `:hyphenate`, a word can be divided at the end of a line, where the TeX
  patterns of a language allow it:

      Typography.layout_paragraph(rich, 220, hyphenate: :en_gb)

  The languages are those of `Tincture.Typography.Hyphen`: `:en_gb`, `:da_dk`,
  `:fi_fi`, `:nb_no` and `:sv_se`. It is off by default, and the text is not
  examined for its language.

    * A word can also be divided after a hyphen of its own, where none is added.
    * Words with a digit, web and e-mail addresses, paths and names with an
      underscore stay whole.
    * A word wider than its line is divided too. If it has no place for that, it
      runs over the edge, as it does without hyphenation.
    * `:greedy` divides a word whenever a part of it fits. `:optimal` weighs a
      hyphen against the spacing, and avoids several in a row.

  In a tagged document the hyphen that is added is marked as a soft one, as ISO
  32000-1 (14.8.2.2.3) asks, so that a reader can put the word together again. In
  one that is not tagged it is a plain hyphen, which most programs that extract
  text join better.

  In Swedish and Norwegian, a compound that drops one of three equal consonants
  takes it back when it is divided there, as "nattåg" does in "natt-tåg". No
  letter is added here, and some of these words are divided as "nat-tåg".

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

  alias Tincture.Font.Context
  alias Tincture.Typography.Hyphen
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Break
  alias Tincture.Typography.RichText.Space
  alias Tincture.Typography.RichText.Word
  alias Tincture.Typography.WordParts

  # The keys layout_paragraph/3 reads; any other warns (W11). The penalties and
  # the cost model are read only when line_break is :optimal.
  @layout_options [
    :align,
    :line_break,
    :justify_max_space_multiplier,
    :justify_min_space_multiplier,
    :line_height,
    :hyphenate,
    :hyphen_left_min,
    :hyphen_right_min,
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

  # layout_paragraph/3 has no document to measure in. What calls it with one
  # passes its fonts on, and does not take this option itself.
  @paragraph_options [:context | @layout_options]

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
          | {:hyphenate, false | Hyphen.locale()}
          | {:hyphen_left_min, pos_integer()}
          | {:hyphen_right_min, pos_integer()}
          | {:widow_penalty, number()}
          | {:orphan_penalty, number()}
          | {:hyphen_penalty, number()}
          | {:fitness_class_penalty, number()}
          | {:consecutive_hyphen_penalty, number()}
  @typedoc "What the functions here take, which are given no document to measure in."
  @type paragraph_option :: option() | {:context, Context.t()}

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
    * `:line_height` — fixed distance between baselines. Without it, each line
      is 1.2 times the largest size in it high, with its baseline 0.8 times that
      size from its top. Lines of one size are 1.2 times that size apart.
    * `:line_break` — `:greedy` (default) or `:optimal`. See the module
      documentation.
    * `:hyphenate` — the language to divide words by at the ends of lines, such
      as `:en_gb`, or `false` (default). See "Hyphenation" in the module
      documentation. Any other language raises `ArgumentError`.
    * `:hyphen_left_min` and `:hyphen_right_min` — with `:hyphenate`, the fewest
      letters of a word before and after a division. Default to `2` and `3`.
    * `:context` — with `:hyphenate`, the `t:Tincture.Font.Context.t/0` to measure
      the parts of words in. Needed for an embedded font only, and not taken by
      the functions that draw, which have the document.
    * `:justify_max_space_multiplier` — with `:justified`, the most a space may
      stretch, as a multiple of its natural width (at least `1.0`). Defaults to
      `:infinity`.
    * `:justify_min_space_multiplier` — with `:justified`, the least a space
      may shrink to, as a multiple of its natural width (above `0`, at most
      `1.0`). Defaults to `1.0`, which disables shrinking.

  The remaining options apply only to `line_break: :optimal`. Penalties are
  non-negative numbers and default to `0`, but for the two for hyphens in text
  that is hyphenated:

    * `:optimal_cost_model` — `:box_glue` (default) or `:quadratic`.
    * `:widow_penalty` — cost of a paragraph's last line holding a single word.
    * `:orphan_penalty` — cost of a paragraph's first line holding a single
      word when more lines follow.
    * `:hyphen_penalty` — cost of ending a line with a hyphen, one that is added
      or one of the text.
    * `:consecutive_hyphen_penalty` — cost of two adjacent lines both ending
      with a hyphen.
    * `:fitness_class_penalty` — cost of adjacent lines whose spacing falls in
      fitness classes more than one apart (tight next to loose).

  A penalty is weighed against what the lines cost. A justified line costs
  `25 * r * r`, where `r` is the width added to its spaces divided by their
  natural width: a line whose spaces are twice as wide as natural costs 25, and
  three times, 100. With a `:justify_max_space_multiplier`, `r` is the part taken of
  the most they may stretch, and the cost `10_000 * r^6`. A line that is not
  justified, and any with `:quadratic`, costs the square of its empty part in
  points.

  With `:hyphenate`, `:hyphen_penalty` and `:consecutive_hyphen_penalty` default to
  25 and 75 in the first case, 1,000 and 3,000 in the second, and 1% and 3% of the
  square of `max_width` in the third.
  """
  @spec layout_paragraph(RichText.t(), number(), [paragraph_option()]) :: [Line.t()]
  def layout_paragraph(%RichText{} = rich, max_width, opts \\ [])
      when is_number(max_width) and max_width > 0 and is_list(opts) do
    Tincture.Options.warn_unknown(
      opts,
      "Tincture.Typography.layout_paragraph/3",
      @paragraph_options
    )

    context = Keyword.get(opts, :context) || Context.new()
    layout_measured(rich, max_width, opts, &Context.measure(context, &1, &2, &3))
  end

  # For a text whose words were measured with `measure`, which measures the parts
  # of the divided ones too: see Tincture.text_paragraph/6.
  @doc false
  @spec layout_measured(RichText.t(), number(), [option()], WordParts.measure()) :: [Line.t()]
  def layout_measured(%RichText{} = rich, max_width, opts, measure) do
    rich |> RichText.unmeasured_fonts() |> ensure_measured!()
    settings = line_settings(opts, measure)

    rich.tokens
    |> split_paragraph_tokens()
    |> Enum.flat_map(&paragraph_lines(&1, max_width, settings))
    |> place_lines(settings)
  end

  # Layout in its steps, for Tincture.Layout.Flow, which keeps the lines that
  # it has already broken: the options read and checked, the lines of a
  # paragraph broken and justified, and the lines placed.
  @doc false
  @spec line_settings([paragraph_option()], WordParts.measure()) :: map()
  def line_settings(opts, measure) do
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
      hyphenation: WordParts.rule(opts, measure),
      penalties: if(line_break == :optimal, do: optimal_penalties(opts))
    }
  end

  # `tokens` are one paragraph, without a line break. Its last line is not
  # stretched to the width.
  @doc false
  @spec paragraph_lines([RichText.token()], number(), map()) :: [Line.t()]
  def paragraph_lines(tokens, max_width, settings) do
    tokens |> break_paragraph(max_width, settings) |> align_lines(max_width, settings)
  end

  defp align_lines(lines, max_width, settings) do
    last_index = length(lines) - 1
    Enum.with_index(lines, &align_line(&1, max_width, settings, &2 == last_index))
  end

  defp break_paragraph(tokens, max_width, %{line_break: :greedy} = settings),
    do: greedy_lines(tokens, max_width, settings)

  defp break_paragraph(tokens, max_width, %{line_break: :optimal} = settings),
    do: optimal_paragraph_lines(tokens, max_width, settings)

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

  defp greedy_lines(tokens, max_width, %{hyphenation: nil} = settings) do
    %{align: align, tuning: justify_space_tuning} = settings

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

  # With hyphenation, a word that does not fit is divided at the last point where
  # its first part does.
  defp greedy_lines(tokens, max_width, settings) do
    {lines, current} =
      tokens
      |> Enum.chunk_while([], &chunk_word/2, &{:cont, Enum.reverse(&1), []})
      |> Enum.reduce({[], @empty_line}, fn
        [], state ->
          state

        [%Word{} | _] = word, {lines, current} ->
          place_word(%{tokens: word, points: nil}, max_width, settings, lines, current)

        [token], {lines, current} ->
          reduce_token(token, max_width, settings.align, settings.tuning, lines, current)
      end)

    current |> emit_line(max_width, settings.align, lines) |> Enum.reverse()
  end

  # `points` is nil until the word turns out not to fit.
  defp place_word(word, max_width, %{align: align, tuning: tuning} = settings, lines, current) do
    candidate = add_word(current, word.tokens)

    if line_can_fit?(candidate, max_width, align, tuning) do
      {lines, candidate}
    else
      word = if word.points, do: word, else: WordParts.word(word.tokens, settings.hyphenation)

      divided =
        word.points
        |> Enum.reverse()
        |> Stream.map(&WordParts.divide(word, &1, settings.hyphenation))
        |> Enum.find(fn {head, _tail} ->
          current |> add_word(head.tokens) |> line_can_fit?(max_width, align, tuning)
        end)

      case {divided, current.tokens, word.points} do
        {{head, tail}, _tokens, _points} ->
          lines = current |> add_word(head.tokens) |> emit_line(max_width, align, lines)
          place_word(tail, max_width, settings, lines, @empty_line)

        {nil, [_ | _], _points} ->
          lines = emit_line(current, max_width, align, lines)
          place_word(word, max_width, settings, lines, @empty_line)

        # Wider than the line: what can stand alone stands alone.
        {nil, [], [point | _]} ->
          {head, tail} = WordParts.divide(word, point, settings.hyphenation)
          lines = [build_line(head.tokens, max_width, align) | lines]
          place_word(tail, max_width, settings, lines, @empty_line)

        {nil, [], []} ->
          Enum.reduce(word.tokens, {lines, current}, fn token, {lines, current} ->
            reduce_token(token, max_width, align, tuning, lines, current)
          end)
      end
    end
  end

  defp add_word(line, tokens), do: Enum.reduce(tokens, line, &add_to_line(&2, &1))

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
      hyphen: hyphen_penalty(opts, :hyphen_penalty),
      fitness_class:
        normalize_penalty(Keyword.get(opts, :fitness_class_penalty, 0), :fitness_class_penalty),
      consecutive_hyphen: hyphen_penalty(opts, :consecutive_hyphen_penalty),
      cost_model: normalize_optimal_cost_model(Keyword.get(opts, :optimal_cost_model, :box_glue))
    }
  end

  # Hyphens cost nothing by default in text that is not hyphenated. In text that
  # is, the default depends on how lines are compared: see default_penalties/4.
  defp hyphen_penalty(opts, field) do
    default = if Keyword.get(opts, :hyphenate, false), do: :default, else: 0

    case Keyword.get(opts, field, default) do
      :default -> :default
      value -> normalize_penalty(value, field)
    end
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

  defp optimal_paragraph_lines(tokens, max_width, settings) do
    lines =
      with %{} = plan <- optimal_plan(tokens, max_width, settings),
           [_ | _] = spans <- build_spans(plan.index, plan.breaks, 0, :none, false, []),
           do: Enum.map(spans, &line_of_span(plan, &1))

    lines || tokens |> trim_line_edges() |> greedy_lines(max_width, settings)
  end

  # The best way to break a paragraph, from its start and from every other place
  # where a line can begin: the breaks are found from the end backwards. Nil if a
  # word is wider than the line.
  #
  # With hyphenation, a word that may be divided is several items, one for each
  # part between its points, and the line breaker sees items as it sees tokens.
  # What a line from one point to another measures is not the sum of its items:
  # it has a hyphen, and other kerning. See measured_parts/3.
  defp optimal_plan(tokens, max_width, %{align: align, hyphenation: rule} = settings) do
    tokens = trim_line_edges(tokens)
    items = if rule, do: items(tokens, max_width, rule), else: tokens

    if tokens != [] and Enum.all?(items, &fits?(&1, max_width, rule)) do
      {index, penalties} =
        if rule do
          {line_index_of_items(items, rule),
           default_penalties(settings.penalties, max_width, align, settings.tuning)}
        else
          {build_line_index(items, inside_words(items, max_width)), settings.penalties}
        end

      %{
        items: List.to_tuple(items),
        index: index,
        breaks: optimal_breaks(index, max_width, penalties, align, settings.tuning),
        max_width: max_width,
        align: align,
        rule: rule
      }
    end
  end

  defp fits?(token, max_width, nil), do: match?(%Space{}, token) or token.width <= max_width
  defp fits?(item, max_width, rule), do: item_fits?(item, max_width, rule)

  defp line_of_span(plan, {start_idx, end_idx}) do
    start_idx..(end_idx - 1)//1
    |> Enum.map(&elem(plan.items, &1))
    |> then(&if(plan.rule, do: tokens_of_items(&1, plan.rule), else: &1))
    |> trim_line_edges()
    |> build_line(plan.max_width, plan.align)
  end

  # The lines of a paragraph in one width, for Tincture.Layout.Flow, which may go
  # on with it in that width from any place. Lines that begin at a place where a
  # line began before are the same lines from there on, so they are kept, by where
  # they begin, and only those before them are broken. A place is how far into the
  # paragraph it is, as WordParts.letters/1 counts.
  @doc false
  @spec paragraph_plan([RichText.token()], non_neg_integer(), number(), map()) :: map()
  def paragraph_plan(tokens, place, max_width, settings) do
    optimal = if settings.line_break == :optimal, do: optimal_plan(tokens, max_width, settings)

    %{
      max_width: max_width,
      optimal: optimal,
      starts: if(optimal, do: item_places(optimal, place), else: %{}),
      optimal_tails: %{},
      greedy_tails: %{}
    }
  end

  # The lines from `place` on, of which `tokens` are the text, each with the
  # largest font size in it.
  @doc false
  @spec lines_from(map(), [RichText.token()], non_neg_integer(), map()) ::
          {[{Line.t(), number()}], map()}
  def lines_from(plan, tokens, place, settings) do
    with %{^place => start} <- plan.starts,
         {new, tail} <- new_spans(plan, {start, :none, false}, []) do
      new = for {key, span} <- new, do: {key, line_of_span(plan.optimal, span)}
      {lines, tails} = add_lines(new, tail, plan.optimal_tails, plan.max_width, settings)
      {lines, %{plan | optimal_tails: tails}}
    else
      _no_optimal_lines ->
        size = if plan.greedy_tails == %{}, do: :all, else: 64
        {new, tail} = new_greedy_lines(plan, tokens, place, size, settings)
        {lines, tails} = add_lines(new, tail, plan.greedy_tails, plan.max_width, settings)
        {lines, %{plan | greedy_tails: tails}}
    end
  end

  # `new` has its last line first. Only the last line of the paragraph has no
  # line after it.
  defp add_lines(new, tail, tails, max_width, settings) do
    Enum.reduce(new, {tail, tails}, fn {key, line}, {tail, tails} ->
      line = align_line(line, max_width, settings, tail == [])
      tail = [{line, line_size(line)} | tail]
      {tail, Map.put(tails, key, tail)}
    end)
  end

  defp new_spans(%{optimal: %{index: index, breaks: breaks}} = plan, {idx, cls, hyphen}, new) do
    start_idx = skip_leading_spaces_index(index, idx)
    key = {start_idx, cls, hyphen}

    case plan.optimal_tails do
      _tails when start_idx >= index.n ->
        {new, []}

      %{^key => tail} ->
        {new, tail}

      _tails ->
        case breaks do
          %{^key => {end_idx, _cls, _hyphen} = next}
          when is_integer(end_idx) and end_idx > start_idx ->
            new_spans(plan, next, [{key, {start_idx, end_idx}} | new])

          _breaks ->
            nil
        end
    end
  end

  # Breaks the first `size` tokens, and more if no line known before is reached.
  # The last line of a part may go on after it.
  defp new_greedy_lines(plan, tokens, place, size, settings) do
    {part, rest} = if size == :all, do: {tokens, []}, else: split_after_word(tokens, size)
    lines = greedy_lines(part, plan.max_width, settings)
    lines = if rest == [], do: lines, else: Enum.drop(lines, -1)

    {keyed, end_place} =
      Enum.map_reduce(lines, place, fn line, place ->
        {{place, line}, place + WordParts.letters_of(line.tokens)}
      end)

    case Enum.split_while(keyed, fn {key, _line} -> not is_map_key(plan.greedy_tails, key) end) do
      {new, [{key, _line} | _]} ->
        {Enum.reverse(new), plan.greedy_tails[key]}

      {new, []} when rest == [] ->
        {Enum.reverse(new), []}

      {new, []} when is_map_key(plan.greedy_tails, end_place) ->
        {Enum.reverse(new), plan.greedy_tails[end_place]}

      _none_known ->
        new_greedy_lines(plan, tokens, place, 2 * size, settings)
    end
  end

  defp split_after_word(tokens, size) do
    {part, rest} = Enum.split(tokens, size)
    {word, rest} = Enum.split_while(rest, &match?(%Word{}, &1))
    {part ++ word, rest}
  end

  # The items by where they begin. A space has the place of the word after it.
  defp item_places(plan, place) do
    {places, _end} =
      plan.items
      |> Tuple.to_list()
      |> Enum.with_index()
      |> Enum.reduce({%{}, place}, fn {item, index}, {places, place} ->
        {before, size} = item_letters(item)
        {Map.put(places, place + before, index), place + size}
      end)

    places
  end

  # How far into its word an item begins, and what it adds to the paragraph. A
  # word is counted at its last part.
  defp item_letters({%{points: _points} = word, _inside?, part}) when is_integer(part) do
    {index, at, _line_end} =
      if part == 0, do: {0, 0, nil}, else: Enum.at(word.points, part - 1)

    before = word.tokens |> Enum.take(index) |> WordParts.letters_of()
    whole = if part == length(word.points), do: WordParts.letters_of(word.tokens), else: 0
    {before + at, whole}
  end

  defp item_letters({token, _inside?, nil}), do: {0, WordParts.letters(token)}
  defp item_letters(token), do: {0, WordParts.letters(token)}

  # An item is a token, whether it goes on with the word before it, and nil; or
  # the part of a word that begins at one of its points, by number.
  defp items(tokens, max_width, rule) do
    tokens
    |> Enum.chunk_while([], &chunk_word/2, &{:cont, Enum.reverse(&1), []})
    |> Enum.flat_map(fn
      [] ->
        []

      [%Word{} | _] = tokens ->
        case WordParts.word(tokens, rule) do
          %{points: []} -> Enum.zip_with(tokens, inside_words(tokens, max_width), &{&1, &2, nil})
          word -> Enum.map(0..length(word.points), &{word, false, &1})
        end

      [token] ->
        [{token, false, nil}]
    end)
  end

  defp item_fits?({%Space{}, _inside?, nil}, _max_width, _rule), do: true
  defp item_fits?({token, _inside?, nil}, max_width, _rule), do: token.width <= max_width

  defp item_fits?({word, _inside?, part}, max_width, rule),
    do: word |> WordParts.between(part, part + 1, rule) |> WordParts.width() <= max_width

  defp tokens_of_items(items, rule) do
    items
    |> Enum.chunk_while([], &chunk_item/2, &{:cont, Enum.reverse(&1), []})
    |> Enum.flat_map(fn
      [] ->
        []

      [{token, _inside?, nil}] ->
        [token]

      [{word, _inside?, first} | _] = parts ->
        last = first + length(parts)

        if first == 0 and last > length(word.points),
          do: word.tokens,
          else: WordParts.between(word, first, last, rule)
    end)
  end

  defp chunk_item({_word, _inside?, part} = item, [_ | _] = items)
       when is_integer(part) and part > 0,
       do: {:cont, [item | items]}

  defp chunk_item(item, items), do: {:cont, Enum.reverse(items), [item]}

  defp line_index_of_items(items, rule) do
    # A word is measured whole at its first item, and its other items add nothing.
    index =
      items
      |> Enum.map(fn
        {token, _inside?, nil} -> token
        {word, _inside?, 0} -> %Word{text: "-", width: WordParts.width(word.tokens)}
        {word, _inside?, part} -> %Word{text: item_text(word, part), width: 0.0}
      end)
      |> build_line_index(
        Enum.map(items, &elem(&1, 1)),
        Enum.map(items, fn {_item, inside?, part} -> inside? or part not in [nil, 0] end)
      )

    measured_parts(index, items, rule)
  end

  # Every part but the last ends a line with a hyphen.
  defp item_text(word, part) do
    if part < length(word.points), do: "-", else: List.last(word.tokens).text
  end

  # A line from `from` to `to` measures `line_ends[to] - line_starts[from]`. At a
  # space both are the sum of what stands before. At a point of a word, a line
  # that ends there has the first part of the word with its hyphen, and one that
  # starts there has the rest of it. Only a line from point to point of one word
  # is measured by itself, in range_width/3.
  defp measured_parts(index, items, rule) do
    inside =
      for {{word, _inside?, part}, position} <- Enum.with_index(items),
          is_integer(part) and part > 0,
          into: %{} do
        word_start = position - part
        point = Enum.at(word.points, part - 1)
        {head, tail} = WordParts.divide(word, point, rule)
        before = elem(index.prefix_width, word_start)

        {position,
         %{
           word: word,
           word_start: word_start,
           line_end: before + WordParts.width(head.tokens),
           line_start: before + WordParts.width(word.tokens) - WordParts.width(tail.tokens)
         }}
      end

    pick = fn key ->
      index.prefix_width
      |> Tuple.to_list()
      |> Enum.with_index(fn width, position ->
        case inside do
          %{^position => point} -> Map.fetch!(point, key)
          _word_boundary -> width
        end
      end)
      |> List.to_tuple()
    end

    # No hyphen is wider than the largest size.
    sizes = for {%{tokens: tokens}, _inside?, 0} <- items, token <- tokens, do: token.size

    %{
      index
      | line_ends: pick.(:line_end),
        line_starts: pick.(:line_start),
        inside: inside,
        to_spare: 1.0 + Enum.max(sizes, fn -> 0 end),
        rule: rule
    }
  end

  # Each way to compare lines has costs of its own size, and the penalties are of
  # that size. docs/design/0.5.6-hyphenated-paragraphs.md has what was measured.
  defp default_penalties(penalties, max_width, align, tuning) do
    {hyphen, consecutive} =
      case {align, penalties.cost_model, tuning.max_multiplier} do
        {:justified, :box_glue, :infinity} ->
          {25.0, 75.0}

        {:justified, :box_glue, _multiplier} ->
          {1_000.0, 3_000.0}

        _square ->
          {0.01 * max_width * max_width, 0.03 * max_width * max_width}
      end

    default = fn
      :default, value -> value
      given, _value -> given
    end

    %{
      penalties
      | hyphen: default.(penalties.hyphen, hyphen),
        consecutive_hyphen: default.(penalties.consecutive_hyphen, consecutive)
    }
  end

  defp optimal_breaks(line_index, max_width, penalties, align, justify_space_tuning) do
    n = line_index.n
    fitness_classes = [:none, 0, 1, 2, 3]
    hyphen_states = [false, true]

    base_costs =
      Enum.reduce(fitness_classes, %{}, fn cls, acc ->
        Enum.reduce(hyphen_states, acc, fn prev_hyphen, acc2 ->
          Map.put(acc2, {n, cls, prev_hyphen}, 0.0)
        end)
      end)

    {_costs, next_break} =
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

    next_break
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
                # The first word may have begun on the line before.
                token_count =
                  range_non_space_count(line_index, start_idx, trimmed_end_idx) +
                    if(is_map_key(line_index.inside, start_idx), do: 1, else: 0)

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
        range_space_width(line_index, start_idx, end_idx) <= max_width + line_index.to_spare
    end)
    |> Enum.reject(&inside_word?(line_index, &1))
  end

  defp inside_word?(%{n: n}, n), do: false
  defp inside_word?(%{inside_word: inside_word}, idx), do: elem(inside_word, idx)

  # Whether each token goes on with the word of the token before it.
  defp inside_words(tokens, max_width) do
    tokens
    |> words(max_width)
    |> Enum.flat_map(fn [_first | rest] -> [false | Enum.map(rest, fn _part -> true end)] end)
  end

  defp build_line_index(tokens, inside_word),
    do: build_line_index(tokens, inside_word, inside_word)

  # `goes_on` says which tokens are not a new word. Between the parts of a word
  # that may be divided a line can end, though the second is not a new word.
  defp build_line_index(tokens, inside_word, goes_on) do
    n = length(tokens)

    {prefix_width_rev, prefix_space_count_rev, prefix_space_width_rev, prefix_non_space_count_rev,
     hyphen_flags_rev, _width, _space_count, _space_width, _non_space_count} =
      Enum.zip_reduce(
        tokens,
        goes_on,
        {[0.0], [0], [0.0], [0], [], 0.0, 0, 0.0, 0},
        fn token,
           goes_on?,
           {prefix_width_acc, prefix_space_count_acc, prefix_space_width_acc,
            prefix_non_space_count_acc, hyphen_flags_acc, width_acc, space_count_acc,
            space_width_acc, non_space_count_acc} ->
          token_width = token.width
          is_space = match?(%Space{}, token)

          next_width = width_acc + token_width
          next_space_count = if is_space, do: space_count_acc + 1, else: space_count_acc
          next_space_width = if is_space, do: space_width_acc + token_width, else: space_width_acc

          next_non_space_count =
            if is_space or goes_on?, do: non_space_count_acc, else: non_space_count_acc + 1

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
      line_ends: prefix_width,
      line_starts: prefix_width,
      inside: %{},
      to_spare: 1.0,
      rule: nil,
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

  defp range_width(%{inside: inside} = line_index, start_idx, end_idx) do
    case inside do
      %{^start_idx => %{word_start: word_start} = from, ^end_idx => %{word_start: word_start}} ->
        from.word
        |> WordParts.between(start_idx - word_start, end_idx - word_start, line_index.rule)
        |> WordParts.width()

      _other ->
        elem(line_index.line_ends, end_idx) - elem(line_index.line_starts, start_idx)
    end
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
  `spill_text`, and `overflow?` set when anything was left over. In `spill_text` a
  word divided by `:hyphenate` is whole again, on the line where it begins; if the
  last line kept ends inside a word, it starts with the rest of that word.

  Takes the same options as `layout_paragraph/3`.
  """
  @spec layout_paragraph_with_spill(RichText.t(), number(), pos_integer(), [paragraph_option()]) ::
          LayoutResult.t()
  def layout_paragraph_with_spill(%RichText{} = rich, max_width, max_lines, opts \\ [])
      when is_number(max_width) and max_width > 0 and is_integer(max_lines) and max_lines > 0 and
             is_list(opts) do
    Tincture.Options.warn_unknown(
      opts,
      "Tincture.Typography.layout_paragraph_with_spill/4",
      @paragraph_options
    )

    lines = layout_paragraph(rich, max_width, Tincture.Options.known(opts, @paragraph_options))
    {visible, spill} = Enum.split(lines, max_lines)

    %LayoutResult{
      lines: visible,
      spill_lines: spill,
      spill_text: WordParts.join_lines(spill),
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

  defp align_line(%Line{} = line, max_width, %{align: :justified, tuning: tuning}, last?) do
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

  defp align_line(%Line{} = line, _max_width, _settings, _last?), do: line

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

    25.0 * ratio * ratio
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
        {positioned, _above} =
          Enum.map_reduce(lines, nil, fn %Line{} = line, above ->
            size = line_size(line)
            y = if above, do: below(above, size), else: 0.0
            {%{line | y: y}, {y, size}}
          end)

        positioned
    end
  end

  # Without :line_height, a line is 1.2 times its size high, and its baseline is
  # 0.8 of its size below its top.
  defp below({y, size}, size), do: y - size * 1.2
  defp below({y, size_above}, size), do: y - (0.4 * size_above + 0.8 * size)

  # The largest font size in a line.
  @doc false
  @spec line_size(Line.t()) :: number()
  def line_size(%Line{tokens: tokens}) do
    size = for %{size: size} <- tokens, reduce: 0, do: (largest -> max(largest, size))
    if size > 0, do: size, else: 12
  end

  # How many of the lines of these sizes stand in a height, from its top.
  @doc false
  @spec lines_in([number()], number(), map()) :: non_neg_integer()
  def lines_in(sizes, height, %{line_height: nil}), do: lines_in(sizes, height)
  def lines_in(_sizes, height, %{line_height: line_height}), do: floor(height / line_height)

  # Lines of one size are counted together, so that no rounding adds up.
  defp lines_in([], _height), do: 0

  defp lines_in([size | _] = sizes, height) do
    line_height = size * 1.2
    room = max(floor(height / line_height), 0)
    same = sizes |> Enum.take(room + 1) |> Enum.take_while(&(&1 == size)) |> length()

    if same > room,
      do: room,
      else: same + lines_in(Enum.drop(sizes, same), height - same * line_height + 1.0e-9)
  end
end
