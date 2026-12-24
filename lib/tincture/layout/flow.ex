defmodule Tincture.Layout.Flow do
  @moduledoc false

  # Rich text on its way through a list of boxes, on one page or many.
  #
  # What does not fit in a box continues in the next one line by line: each
  # line left over is a paragraph of its own there. Such a line nearly always
  # comes out as the same single line again, in every box after that. So a
  # line is broken once and kept, and a box breaks only the lines that are new
  # to it, instead of all the text still to come.
  #
  # The text is a list of paragraphs. A paragraph holds its measured tokens
  # and its lines, for each width it has been broken to. `repeats` says that
  # its tokens, carried over whole, are known to come out as they are, so that
  # where it is a single line, that line continues as this same paragraph:
  # `:styled` when the runs keep their styles, as from box to box, and `:plain`
  # when the text also takes the style of the first run, as from page to page.

  alias Tincture.Font.Context
  alias Tincture.Typography
  alias Tincture.Typography.LayoutResult
  alias Tincture.Typography.Line
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Break
  alias Tincture.Typography.RichText.Run
  alias Tincture.Typography.RichText.Word
  alias Tincture.Typography.WordParts

  @enforce_keys [:context, :first_run, :size, :text, :paragraphs]
  defstruct [:context, :first_run, :size, :text, :paragraphs, carried: [], unmeasured: []]

  # A line in the forms it can be drawn in: as it was broken, as it is when
  # another line follows, and as it is when it ends the text. `size` is the
  # largest font size in it.
  @typep line_forms :: %{broken: Line.t(), followed: Line.t(), last: Line.t(), size: number()}

  @typep paragraph :: %{
           tokens: [RichText.token()],
           lines: %{number() => [line_forms()]},
           repeats: nil | :styled | :plain
         }

  # A line and, when it is the only one of its paragraph, that paragraph.
  @typep row :: {line_forms(), paragraph() | nil}

  @opaque t :: %__MODULE__{
            context: Context.t(),
            first_run: Run.t(),
            size: number(),
            text: String.t(),
            paragraphs: [paragraph()],
            carried: [row()],
            unmeasured: [String.t()]
          }

  @doc false
  @spec new(RichText.t(), Context.t()) :: t()
  def new(%RichText{} = rich, %Context{} = context) do
    # Widths were measured when the rich text was built, which may have been
    # before the document existed, and an embedded font's metrics live on the
    # document. Measuring again is what lets an embedded font be laid out.
    measured = RichText.remeasure(rich, context)

    %__MODULE__{
      context: context,
      first_run: List.first(rich.runs, %Run{}),
      size: Enum.reduce(rich.runs, 0, &max(&2, &1.size)),
      text: rich_to_text(rich),
      paragraphs: paragraphs(measured.tokens),
      unmeasured: RichText.unmeasured_fonts(measured)
    }
  end

  @doc false
  @spec text(t()) :: String.t()
  def text(%__MODULE__{text: text}), do: text

  @doc false
  @spec blank?(t()) :: boolean()
  def blank?(%__MODULE__{text: text}), do: String.trim_leading(text) == ""

  # The largest size in the text, from which a box takes its line height.
  @doc false
  @spec size(t()) :: number()
  def size(%__MODULE__{size: size}), do: if(size > 0, do: size, else: 12)

  # Lays the text out at `width` and keeps `max_lines` lines. Returns the
  # result, and the text left over as it continues in the next box.
  @doc false
  @spec layout(t(), number(), non_neg_integer(), keyword()) :: {LayoutResult.t(), t()}
  def layout(%__MODULE__{} = flow, width, max_lines, opts) do
    Typography.ensure_measured!(flow.unmeasured)
    settings = Typography.line_settings(opts, flow.context)

    rows = flow |> carry_over() |> Enum.flat_map(&rows(&1, width, settings))
    {lines, spill_lines} = rows |> place(settings) |> Enum.split(max_lines)
    carried = Enum.drop(rows, max_lines)
    spill_text = WordParts.join_lines(spill_lines)

    result = %LayoutResult{
      lines: lines,
      spill_lines: spill_lines,
      spill_text: spill_text,
      overflow?: spill_lines != []
    }

    rest = %__MODULE__{
      flow
      | paragraphs: [],
        carried: carried,
        text: spill_text,
        size: Enum.reduce(carried, 0, fn {line, _paragraph}, size -> max(size, line.size) end)
    }

    {result, rest}
  end

  # The text as it continues on a new page: all of it in the first run's style.
  @doc false
  @spec restyle(t()) :: t()
  def restyle(%__MODULE__{first_run: run} = flow) do
    paragraphs = flow |> carry_over() |> Enum.flat_map(&restyle_paragraph(&1, run, flow.context))
    %__MODULE__{flow | paragraphs: paragraphs, carried: [], size: run.size}
  end

  defp restyle_paragraph(%{repeats: :plain} = paragraph, _run, _context), do: [paragraph]

  defp restyle_paragraph(paragraph, run, context) do
    tokens =
      if divided?(paragraph.tokens) do
        remeasure(WordParts.restyle(paragraph.tokens, run), context)
      else
        text = Enum.map_join(paragraph.tokens, "", & &1.text)
        plain = %Run{text: text, font: run.font, size: run.size, style: run.style}
        RichText.from_runs([plain], context: context).tokens
      end

    if paragraph.repeats == :styled and tokens == paragraph.tokens,
      do: [%{paragraph | repeats: :plain}],
      else: paragraphs(tokens)
  end

  # The paragraphs that the lines left over by the last box are in the next.
  # This waits until there is a next box, since the last one needs none.
  defp carry_over(%__MODULE__{carried: carried} = flow) do
    flow.paragraphs ++ Enum.flat_map(carried, &carry_line(&1, flow.context))
  end

  defp carry_line({_line, %{repeats: repeats} = paragraph}, _context) when repeats != nil,
    do: [paragraph]

  defp carry_line({line, paragraph}, context) do
    # Read again as text, a part of a word would be a word.
    tokens =
      if divided?(line.broken.tokens),
        do: line.broken.tokens,
        else: RichText.from_tokens(line.broken.tokens).tokens

    case {remeasure(tokens, context), paragraph} do
      {same, %{tokens: same}} -> [%{paragraph | repeats: :styled}]
      {tokens, _paragraph} -> paragraphs(tokens)
    end
  end

  defp divided?(tokens), do: Enum.any?(tokens, &match?(%Word{part: %{}}, &1))

  defp remeasure(tokens, context),
    do: RichText.remeasure(%RichText{tokens: tokens}, context).tokens

  defp paragraphs(tokens) do
    for tokens <- Typography.split_paragraph_tokens(tokens),
        do: %{tokens: tokens, lines: %{}, repeats: nil}
  end

  defp rows(paragraph, width, settings) do
    paragraph = break(paragraph, width, settings)

    case Map.fetch!(paragraph.lines, width) do
      [line] -> [{line, paragraph}]
      lines -> Enum.map(lines, &{&1, nil})
    end
  end

  defp break(%{lines: lines} = paragraph, width, _settings) when is_map_key(lines, width),
    do: paragraph

  defp break(paragraph, width, settings) do
    lines =
      for line <- Typography.break_lines(paragraph.tokens, width, settings) do
        %{
          broken: line,
          followed: Typography.align_line(line, width, settings, false),
          last: Typography.align_line(line, width, settings, true),
          size: Enum.reduce(line.tokens, 0, &max(&2, &1.size))
        }
      end

    %{paragraph | lines: Map.put(paragraph.lines, width, lines)}
  end

  defp place([], _settings), do: []

  defp place(rows, settings) do
    [{last, _paragraph} | before] = Enum.reverse(rows)

    before
    |> Enum.reduce([last.last], fn {line, _paragraph}, lines -> [line.followed | lines] end)
    |> Typography.place_lines(settings)
  end

  defp rich_to_text(%RichText{tokens: []} = rich), do: Enum.map_join(rich.runs, "", & &1.text)

  defp rich_to_text(%RichText{tokens: tokens}) do
    Enum.map_join(tokens, "", fn
      %Break{} -> "\n"
      token -> token.text
    end)
  end
end
