defmodule Tincture.Layout.Flow do
  @moduledoc false

  # Rich text on its way through a list of boxes, on one page or many.
  #
  # The text is a list of paragraphs, and each is broken into lines as a whole.
  # A box takes the first lines that are left, and what is left of a paragraph
  # goes on in the next box as the same paragraph: in the lines it has, where
  # that box is as wide, and broken again from there on where it is not. So the
  # lines of a long text are broken once, however many boxes of one width it
  # runs through.

  alias Tincture.Font.Context
  alias Tincture.Typography
  alias Tincture.Typography.LayoutResult
  alias Tincture.Typography.Line
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Break
  alias Tincture.Typography.RichText.Space
  alias Tincture.Typography.WordParts

  @enforce_keys [:context, :text, :paragraphs]
  defstruct [:context, :text, :paragraphs, begun?: false, unmeasured: []]

  # The measured tokens still to be drawn, their text, and the lines they were
  # broken into last, in the width `width`, each with the largest font size in
  # it. `place` is how much of the paragraph was drawn before, and `plans` has
  # what is known of its lines in each width.
  @typep paragraph :: %{
           tokens: [RichText.token()],
           text: String.t(),
           place: non_neg_integer(),
           width: number() | nil,
           lines: [{Line.t(), number()}],
           plans: %{number() => map()}
         }

  # The number of lines that a box has of a paragraph, and whether the paragraph
  # began in a box before.
  @type part :: {pos_integer(), boolean()}

  @opaque t :: %__MODULE__{
            context: Context.t(),
            text: String.t(),
            paragraphs: [paragraph()],
            begun?: boolean(),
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
      text: rich_to_text(rich),
      paragraphs:
        for(
          tokens <- Typography.split_paragraph_tokens(measured.tokens),
          do: %{
            tokens: tokens,
            text: tokens_text(tokens),
            place: 0,
            width: nil,
            lines: [],
            plans: %{}
          }
        ),
      unmeasured: RichText.unmeasured_fonts(measured)
    }
  end

  @doc false
  @spec text(t()) :: String.t()
  def text(%__MODULE__{text: text}), do: text

  @doc false
  @spec blank?(t()) :: boolean()
  def blank?(%__MODULE__{text: text}), do: String.trim_leading(text) == ""

  # Whether a box before has lines of the text.
  @doc false
  @spec begun?(t()) :: boolean()
  def begun?(%__MODULE__{begun?: begun?}), do: begun?

  # Lays the text out at `width` and keeps the lines that stand in `height`.
  # Returns the result, the paragraphs that its lines are of, and the text left over as it
  # continues in the next box.
  @doc false
  @spec layout(t(), number(), number(), keyword()) :: {LayoutResult.t(), [part()], t()}
  def layout(%__MODULE__{} = flow, width, height, opts) do
    Typography.ensure_measured!(flow.unmeasured)
    settings = settings(flow, opts)

    paragraphs = Enum.map(flow.paragraphs, &break(&1, width, settings))

    {lines, sizes} = paragraphs |> Enum.flat_map(& &1.lines) |> Enum.unzip()

    {lines, spill_lines} =
      lines
      |> Typography.place_lines(settings)
      |> Enum.split(Typography.lines_in(sizes, height, settings))

    left = drop_lines(paragraphs, length(lines), settings)
    spill_text = Enum.map_join(left, "\n", & &1.text)

    result = %LayoutResult{
      lines: lines,
      spill_lines: spill_lines,
      spill_text: spill_text,
      overflow?: spill_lines != []
    }

    rest = %__MODULE__{flow | paragraphs: left, text: spill_text}
    {result, parts(paragraphs, length(lines)), begun(rest, lines)}
  end

  defp settings(%__MODULE__{context: context}, opts),
    do: Typography.line_settings(opts, &Context.measure(context, &1, &2, &3))

  defp begun(flow, []), do: flow
  defp begun(%__MODULE__{} = flow, _lines), do: %__MODULE__{flow | begun?: true}

  defp parts([%{lines: lines, place: place} | rest], count) when count > 0 do
    case min(length(lines), count) do
      0 -> parts(rest, count)
      drawn -> [{drawn, place > 0} | parts(rest, count - drawn)]
    end
  end

  defp parts(_paragraphs, _count), do: []

  defp break(%{width: width} = paragraph, width, _settings), do: paragraph

  defp break(%{tokens: tokens, place: place, plans: plans} = paragraph, width, settings) do
    plan = plans[width] || Typography.paragraph_plan(tokens, place, width, settings)
    {lines, plan} = Typography.lines_from(plan, tokens, place, settings)
    %{paragraph | width: width, lines: lines, plans: Map.put(plans, width, plan)}
  end

  # What is left of the paragraphs after their first `count` lines. One of spaces
  # has no lines, and nothing to draw.
  defp drop_lines([], _count, _settings), do: []

  defp drop_lines([%{lines: lines} = paragraph | rest] = paragraphs, count, settings) do
    cond do
      count >= length(lines) -> drop_lines(rest, count - length(lines), settings)
      count == 0 -> paragraphs
      true -> [drop_lines_of(paragraph, count, settings) | rest]
    end
  end

  defp drop_lines_of(paragraph, count, settings) do
    {drawn, left} = Enum.split(paragraph.lines, count)
    drawn = Enum.map(drawn, &elem(&1, 0))
    {tokens, before} = WordParts.after_lines(paragraph.tokens, drawn, settings.hyphenation)
    <<_drawn::binary-size(before), text::binary>> = paragraph.text
    place = paragraph.place + Enum.reduce(drawn, 0, &(&2 + WordParts.letters_of(&1.tokens)))
    %{paragraph | tokens: tokens, text: text, place: place, lines: left}
  end

  # Without the spaces at the end, which are never drawn. A no-break space is a
  # word, and is.
  defp tokens_text(tokens) do
    tokens
    |> Enum.reverse()
    |> Enum.drop_while(&match?(%Space{}, &1))
    |> Enum.reverse()
    |> Enum.map_join("", & &1.text)
  end

  defp rich_to_text(%RichText{tokens: []} = rich), do: Enum.map_join(rich.runs, "", & &1.text)

  defp rich_to_text(%RichText{tokens: tokens}) do
    Enum.map_join(tokens, "", fn
      %Break{} -> "\n"
      token -> token.text
    end)
  end
end
