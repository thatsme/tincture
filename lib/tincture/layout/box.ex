defmodule Tincture.Layout.Box do
  @moduledoc """
  Text flow within a bounded region, and across several of them.

  `flow_text/7` fills one box and reports what did not fit. `flow_across_boxes/4`
  threads a single body of text through a list of boxes in order, which is how
  multi-column layouts work: each column is a box, and text continues into the
  next when one fills.

      columns = [{50, 700, 240, 600}, {310, 700, 240, 600}]

      {pdf, result} = Box.flow_across_boxes(pdf, rich_text, columns, line_height: 14)

      if result.overflow? do
        # result.spill_text is what did not fit in any box
      end

  Boxes are `{x, y, width, height}` in PDF user space, with `y` at the box's
  **top** edge — text flows downward from there. The first baseline is 0.8 times
  the size of the first line below it. `Tincture.text_paragraph/6` differs: its
  `y` is the first baseline.

  Text that goes on in the next box goes on as the same paragraph. Where that box
  has another width, the rest of the paragraph is broken into lines for it.

  ## Tagging

  In a tagged document each paragraph of the flowed text, up to a line break, is
  marked up as a `/P`. One that goes on in another box or on another page stays
  one element. Two options control that:

    * `:tag` — `:auto` (the default) tags only when the document is already
      being tagged, `true` always, `false` never
    * `:tag_as` — the structure element, `:p` by default. Any other holds the
      whole text as one element, line breaks included, except `:figure`, which is
      one for each box. Pass `:artifact` for decoration.

  `:artifact` matters more than it looks. A watermark, a running strapline or a
  repeated sidebar label is text a reader should *skip*, and marking it `/P`
  means it is announced on every page — worse than not tagging at all. Structure
  that is well-formed but wrong is the failure a conformance checker cannot see
  for you.

      # Announced as content.
      Box.flow_text(pdf, x, y, w, h, body)

      # Skipped, correctly.
      Box.flow_text(pdf, x, y, w, h, watermark, tag_as: :artifact)
  """

  alias Tincture.Font.Context
  alias Tincture.Layout.Flow
  alias Tincture.PDF
  alias Tincture.PDF.Ops
  alias Tincture.Typography
  alias Tincture.Typography.LayoutResult
  alias Tincture.Typography.Line
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Break
  alias Tincture.Typography.RichText.Space
  alias Tincture.Typography.RichText.Word

  @type option ::
          Typography.option()
          | {:rotate, number()}
          | {:tag, boolean() | :auto}
          | {:tag_as, atom()}
  @type box :: {number(), number(), number(), number()}

  defmodule FlowResult do
    @moduledoc """
    What `flow_text/7` and `flow_across_boxes/4` managed to place.

    `overflow?` is true when the text did not fit, and `spill_text` is what was
    left over — pass it to another box, or another page.
    """

    @type t :: %__MODULE__{
            box_results: [LayoutResult.t()],
            boxes_used: non_neg_integer(),
            overflow?: boolean(),
            spill_text: String.t()
          }

    defstruct box_results: [],
              boxes_used: 0,
              overflow?: false,
              spill_text: ""
  end

  @doc false
  # The keys flow_text/7 reads: its own, and the layout keys it passes on.
  @spec flow_options() :: [atom()]
  def flow_options, do: [:rotate, :tag, :tag_as | Typography.layout_options()]

  @doc """
  Lay out rich text inside one box and draw the lines that fit.

  `y` is the box's top edge. The text is re-measured against the document
  first, so embedded fonts lay out correctly. As many lines are drawn as fit in
  `height`; the rest is returned, not drawn.

  Returns the document and a `Tincture.Typography.LayoutResult`: `lines` were
  drawn, `spill_lines` and `spill_text` did not fit, and `overflow?` says
  whether anything was left over. The `y` of a line is its offset from the first
  baseline. `spill_text` has line breaks where the text has them, and not at the
  ends of lines.

  ## Options

  Takes the options of `Tincture.Typography.layout_paragraph/3`, plus:

    * `:rotate` — turn the text by this many degrees, anticlockwise, about the
      point `x`, `y`. The lines are laid out for the box as it is without it.
    * `:tag` and `:tag_as` — see "Tagging" in the module documentation.

  Without `:line_height`, each line is 1.2 times the largest size in it high, and
  the box holds as many as fit.
  """
  @spec flow_text(PDF.t(), number(), number(), number(), number(), RichText.t(), [option()]) ::
          {PDF.t(), LayoutResult.t()}
  # credo:disable-for-next-line Credo.Check.Refactor.FunctionArity
  def flow_text(%PDF{} = pdf, x, y, width, height, %RichText{} = rich_text, opts \\ [])
      when is_number(x) and is_number(y) and is_number(width) and width > 0 and is_number(height) and
             height > 0 and is_list(opts) do
    Tincture.Options.warn_unknown(opts, "Tincture.Layout.Box.flow_text/7", flow_options())

    Ops.check_missing_glyphs(fn ->
      flow = Flow.new(rich_text, Context.from_pdf(pdf))
      {next_pdf, result, _rest} = draw_box(pdf, {x, y, width, height}, flow, opts)
      {next_pdf, result}
    end)
  end

  # credo:disable-for-next-line /^Elixir\.Credo\.Check\.Refactor\.(CyclomaticComplexity|FunctionArity)$/
  defp draw_box(pdf, {x, y, width, height}, flow, opts) do
    rotate = Keyword.get(opts, :rotate)

    if not is_nil(rotate) and not is_number(rotate) do
      raise ArgumentError, "rotate option must be a number of degrees"
    end

    tagging? = resolve_tagging(opts, pdf)
    tag = Keyword.get(opts, :tag_as, :p)
    layout_opts = Tincture.Options.known(opts, Typography.layout_options())

    validate_line_height!(layout_opts)
    {result, parts, rest} = Flow.layout(flow, width, height, layout_opts)
    baseline = y - first_baseline(result.lines)
    begun? = Flow.begun?(flow)

    rendered_pdf =
      draw_parts(pdf, elements(parts, tagging?, tag, begun?), result.lines, fn acc, lines ->
        render_lines(acc, x, baseline, lines, rotate && {{x, y}, rotate})
      end)

    {rendered_pdf, result, rest}
  end

  # Defaults to tagging only when the caller is already tagging, as
  # `Tincture.Layout.Table.render/6` does. A box is flowed text and belongs in
  # the structure tree, but a tree holding one paragraph and nothing else reads
  # worse than no tree at all.
  defp resolve_tagging(opts, pdf) do
    case Keyword.get(opts, :tag, :auto) do
      :auto -> PDF.tagged?(pdf) or pdf.structure_stack != []
      true -> true
      false -> false
      other -> raise ArgumentError, ":tag must be true, false or :auto, got: #{inspect(other)}"
    end
  end

  # The elements that the lines of a box go into, in order: how many lines each
  # has, its tag, and whether it was begun in a box before.
  defp elements([], _tagging?, _tag, _begun?), do: []

  defp elements(parts, true, :p, _begun?),
    do: for({count, begun?} <- parts, do: {count, :p, begun?})

  defp elements(parts, tagging?, tag, begun?) do
    count = parts |> Enum.map(&elem(&1, 0)) |> Enum.sum()
    [{count, tagging? && tag, begun? and tag not in [:artifact, :figure]}]
  end

  defp draw_parts(pdf, elements, lines, draw) do
    {pdf, []} =
      Enum.reduce(elements, {pdf, lines}, fn {count, tag, begun?}, {pdf, lines} ->
        {own, lines} = Enum.split(lines, count)
        {tag_lines(pdf, tag, begun?, &draw.(&1, own)), lines}
      end)

    pdf
  end

  defp tag_lines(pdf, false, _begun?, fun), do: fun.(pdf)

  # Decoration is not content. A watermark, a running strapline, a repeated
  # sidebar label - flowed text that a reader should skip rather than announce.
  # Tagging it `/P` is worse than not tagging at all, because the reader then
  # reads it out on every page, and veraPDF does not report it: it checks that
  # the structure is well-formed, not that it is right.
  defp tag_lines(pdf, :artifact, _begun?, fun), do: Tincture.artifact(pdf, fun)

  defp tag_lines(pdf, _tag, true, fun),
    do: pdf |> PDF.continue_structure() |> fun.() |> PDF.end_structure()

  defp tag_lines(pdf, tag, false, fun), do: Tincture.tag(pdf, tag, [], fun)

  @doc """
  Flow one body of rich text through a list of boxes in order.

  Each box is `{x, y, width, height}` with `y` at its top edge. Text that does
  not fit in one box continues in the next, keeping its styling; flow stops as
  soon as the text is used up, so later boxes may be left empty.

  Returns the document and a `FlowResult`: one `LayoutResult` per box used,
  the number of boxes used, and in `spill_text` whatever did not fit in any of
  them.

  Takes the same options as `flow_text/7`, applied to every box. Raises
  `ArgumentError` for a malformed box tuple.
  """
  @spec flow_across_boxes(PDF.t(), RichText.t(), [box()], [option()]) :: {PDF.t(), FlowResult.t()}
  def flow_across_boxes(%PDF{} = pdf, %RichText{} = rich_text, boxes, opts \\ [])
      when is_list(boxes) and is_list(opts) do
    Tincture.Options.warn_unknown(opts, "Tincture.Layout.Box.flow_across_boxes/4", flow_options())
    opts = Tincture.Options.known(opts, flow_options())

    Ops.check_missing_glyphs(fn ->
      flow = Flow.new(rich_text, Context.from_pdf(pdf))
      {next_pdf, result, _rest} = draw_across_boxes(pdf, flow, boxes, opts)
      {next_pdf, result}
    end)
  end

  # Draws the text on, for flow_across_boxes/4 and, page after page, for
  # Tincture.Layout.Template. Returns the text left over as well.
  @doc false
  @spec draw_across_boxes(PDF.t(), Flow.t(), [box()], [option()]) ::
          {PDF.t(), FlowResult.t(), Flow.t() | nil}
  def draw_across_boxes(pdf, flow, boxes, opts) do
    {pdf, rest, results} =
      Enum.reduce_while(boxes, {pdf, flow, []}, fn box, {pdf, flow, results} ->
        if Flow.blank?(flow),
          do: {:halt, {pdf, flow, results}},
          else: pdf |> draw_box(validate_box(box), flow, opts) |> next_box(results)
      end)

    spill_text = if rest, do: Flow.text(rest), else: ""

    result = %FlowResult{
      box_results: Enum.reverse(results),
      boxes_used: length(results),
      overflow?: spill_text != "",
      spill_text: spill_text
    }

    {pdf, result, rest}
  end

  defp next_box({pdf, %{overflow?: true} = result, rest}, results),
    do: {:cont, {pdf, rest, [result | results]}}

  defp next_box({pdf, result, _rest}, results), do: {:halt, {pdf, nil, [result | results]}}

  defp validate_line_height!(opts) do
    case Keyword.get(opts, :line_height) do
      value when is_nil(value) or (is_number(value) and value > 0) -> :ok
      _ -> raise ArgumentError, "line_height must be a positive number"
    end
  end

  # How far the first baseline is below the top of the box: the share of the size
  # that Tincture.Layout.Table has above the text of a cell.
  defp first_baseline([]), do: 0
  defp first_baseline([first | _]), do: 0.8 * Typography.line_size(first)

  defp render_lines(pdf, base_x, base_y, lines, turn) do
    PDF.append_each(pdf, lines, fn %Line{} = line, acc_pdf ->
      render_line(acc_pdf, base_x + line.x, base_y + line.y, line.tokens, turn)
    end)
  end

  defp render_line(pdf, start_x, line_y, tokens, turn) do
    {next_pdf, _cursor_x} =
      Enum.reduce(tokens, {pdf, start_x * 1.0}, fn token, {acc_pdf, cursor_x} ->
        render_token(token, acc_pdf, cursor_x, line_y * 1.0, turn)
      end)

    next_pdf
  end

  # An added hyphen is drawn by itself where it is to be read as one.
  defp render_token(%Word{part: %{line_end: :added}} = word, pdf, cursor_x, line_y, turn) do
    if PDF.tagged_content_open?(pdf) do
      hyphen = %{word | text: "-", part: nil}
      width = Context.text_width(Context.from_pdf(pdf), word.font, word.size, "-")

      body = %{
        word
        | text: String.trim_trailing(word.text, "-"),
          width: word.width - width,
          part: nil
      }

      {pdf, _x} = render_token(body, pdf, cursor_x, line_y, turn)
      hyphen_x = cursor_x + body.width

      pdf =
        PDF.with_replacement_text(pdf, "\u00AD", fn pdf ->
          pdf |> then(&render_token(hyphen, &1, hyphen_x, line_y, turn)) |> elem(0)
        end)

      {pdf, cursor_x + word.width}
    else
      render_token(%{word | part: nil}, pdf, cursor_x, line_y, turn)
    end
  end

  defp render_token(%Word{} = word, pdf, cursor_x, line_y, turn) do
    next_pdf =
      pdf
      |> Tincture.set_font(word.font, word.size)
      |> then(fn doc ->
        case turn do
          {origin, degrees} ->
            {x, y} = Ops.turned({cursor_x, line_y}, origin, degrees)
            Tincture.text_at_rotated(doc, x, y, degrees, word.text)

          nil ->
            Tincture.text_at(doc, cursor_x, line_y, word.text)
        end
      end)

    {next_pdf, cursor_x + word.width}
  end

  defp render_token(%Space{} = space, pdf, cursor_x, _line_y, _turn) do
    {pdf, cursor_x + space.width}
  end

  defp render_token(%Break{}, pdf, cursor_x, _line_y, _turn) do
    {pdf, cursor_x}
  end

  defp validate_box({x, y, width, height})
       when is_number(x) and is_number(y) and is_number(width) and width > 0 and is_number(height) and
              height > 0 do
    {x, y, width, height}
  end

  defp validate_box(other) do
    raise ArgumentError, "invalid box tuple: #{inspect(other)}"
  end
end
