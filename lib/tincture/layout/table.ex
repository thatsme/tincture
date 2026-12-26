defmodule Tincture.Layout.Table do
  @moduledoc """
  Tabular layout with headers, borders and automatic column widths.

  Pass `:auto` for the column spec to size columns from their content, or a
  list of explicit widths in points.

      rows = [
        ["Item", "Qty", "Total"],
        ["Widget", "2", "$40.00"],
        ["Gadget", "1", "$15.00"]
      ]

      {pdf, result} =
        Table.render(pdf, 50, 700, :auto, rows,
          header_rows: 1,
          header_font: "Helvetica-Bold",
          table_width: 500
        )

  Cell text is escaped, so values containing parentheses or backslashes cannot
  break the content stream. Each cell is drawn as a single line of text; cells
  do not wrap, and text wider than its column runs into the next one. Every row
  has the same height, and `:valign` places the text within it. A table does not
  continue on another page: rows below the page are drawn outside it.
  """

  alias Tincture.Font.Context
  alias Tincture.PDF
  alias Tincture.PDF.Ops

  # The keys render/6 reads; any other warns (W11). :min_col_width and
  # :table_width are read only for an :auto column spec.
  @render_options [
    :padding,
    :font_size,
    :row_height,
    :border,
    :valign,
    :font,
    :header_font,
    :header_rows,
    :tag,
    :min_col_width,
    :table_width
  ]

  @type row :: [term()]

  @type option ::
          {:font, String.t()}
          | {:header_font, String.t()}
          | {:font_size, number()}
          | {:padding, number()}
          | {:valign, :top | :middle | :bottom}
          | {:border, boolean()}
          | {:header_rows, non_neg_integer()}
          | {:row_height, number()}
          | {:table_width, number()}
          | {:min_col_width, number()}
          | {:tag, boolean() | :auto}

  defmodule RenderResult do
    @moduledoc """
    Where a rendered table ended, so the next element can be placed below it.
    """

    @type t :: %__MODULE__{
            widths: [float()],
            row_height: float(),
            height: float(),
            rows: non_neg_integer(),
            columns: non_neg_integer()
          }

    defstruct widths: [],
              row_height: 0.0,
              height: 0.0,
              rows: 0,
              columns: 0
  end

  @doc """
  Draw a table with its top-left corner at X/Y.

  `rows` is a non-empty list of rows, each a list of cells with the same length.
  Cells are converted with `to_string/1`. `column_spec` is either a list of
  positive widths in points, one per column, or `:auto`, which sizes each column
  to its widest cell, in the font it is drawn in, plus padding on both sides.

  Returns the document and a `RenderResult` giving the column widths, the row
  height and the table's total height, so the next element can be placed below
  it.

  ## Options

    * `:font` — font for body cells. Defaults to `"Helvetica"`.
    * `:header_font` — font for header cells. Defaults to `"Helvetica-Bold"`.
    * `:font_size` — defaults to `12`.
    * `:header_rows` — how many leading rows are headers. Defaults to `0`.
    * `:padding` — space inside each cell, in points. Defaults to `4`.
    * `:row_height` — height of every row. Defaults to
      `font_size * 1.4 + padding * 2`.
    * `:valign` — `:top` (default), `:middle` or `:bottom`.
    * `:border` — draw cell borders. Defaults to `true`.
    * `:table_width` — with `:auto`, scale the measured widths to this total.
      Below the measured total, columns can be narrower than their text and than
      `:min_col_width`.
    * `:min_col_width` — with `:auto`, the narrowest a column may be. Defaults
      to `20`.
    * `:tag` — `:auto` (default) tags the table only when the document is
      already being tagged, `true` always, `false` never. A tagged table is
      written as `/Table`, with header rows under `/THead`, the remaining rows
      under `/TBody`, and header cells as `/TH` with column scope.

  Raises `ArgumentError` for ragged rows, a width list of the wrong length, or
  an invalid option value.
  """
  @spec render(PDF.t(), number(), number(), [number()] | :auto, [row()], [option()]) ::
          {PDF.t(), RenderResult.t()}
  def render(%PDF{} = pdf, x, y, column_spec, rows, opts \\ [])
      when is_number(x) and is_number(y) and is_list(rows) and is_list(opts) do
    Tincture.Options.warn_unknown(opts, "Tincture.Layout.Table.render/6", @render_options)
    Ops.check_missing_glyphs(fn -> draw_table(pdf, x, y, column_spec, rows, opts) end)
  end

  # credo:disable-for-next-line Credo.Check.Refactor.ABCSize
  defp draw_table(pdf, x, y, column_spec, rows, opts) do
    {normalized_rows, column_count} = normalize_rows(rows)
    padding = resolve_padding(opts)
    font_size = resolve_font_size(opts)
    row_height = resolve_row_height(opts, font_size, padding)
    context = Context.from_pdf(pdf)

    widths =
      resolve_widths(
        column_spec,
        normalized_rows,
        column_count,
        opts,
        padding,
        font_size,
        context
      )

    border? = Keyword.get(opts, :border, true)
    valign = resolve_valign(opts)
    font = Keyword.get(opts, :font, "Helvetica")
    header_font = Keyword.get(opts, :header_font, "Helvetica-Bold")
    header_rows = max(Keyword.get(opts, :header_rows, 0), 0)

    tag? = resolve_tagging(opts, pdf)

    layout = %{
      x: x * 1.0,
      y: y * 1.0,
      widths: widths,
      row_height: row_height,
      padding: padding,
      font_size: font_size,
      valign: valign,
      font: font,
      header_font: header_font,
      header_rows: header_rows,
      border?: border?,
      tag?: tag?
    }

    rendered_pdf =
      maybe_tag(pdf, tag?, :table, [], fn tagged_pdf ->
        render_rows(tagged_pdf, normalized_rows, layout)
      end)

    result = %RenderResult{
      widths: widths,
      row_height: row_height,
      height: row_height * length(normalized_rows),
      rows: length(normalized_rows),
      columns: column_count
    }

    {rendered_pdf, result}
  end

  # Header rows are wrapped in /THead and the rest in /TBody, which is what
  # lets a reader repeat headers when a table is spoken row by row.
  defp render_rows(pdf, rows, %{tag?: false} = layout) do
    draw_rows(pdf, Enum.with_index(rows), layout)
  end

  defp render_rows(pdf, rows, %{header_rows: 0} = layout) do
    indexed = Enum.with_index(rows)

    maybe_tag(pdf, true, :tbody, [], &draw_rows(&1, indexed, layout))
  end

  defp render_rows(pdf, rows, layout) do
    indexed = Enum.with_index(rows)
    {head, body} = Enum.split(indexed, layout.header_rows)

    pdf
    |> maybe_tag(true, :thead, [], &draw_rows(&1, head, layout))
    |> maybe_tag(body != [], :tbody, [], &draw_rows(&1, body, layout))
  end

  defp draw_rows(pdf, indexed_rows, layout) do
    PDF.append_each(pdf, indexed_rows, fn {row, row_index}, acc_pdf ->
      maybe_tag(acc_pdf, layout.tag?, :tr, [], &draw_row(&1, row, row_index, layout))
    end)
  end

  defp draw_row(pdf, row, row_index, layout) do
    {row_pdf, _cursor_x} =
      row
      |> Enum.with_index()
      |> Enum.reduce({pdf, layout.x}, fn {cell, col_index}, {row_acc_pdf, cursor_x} ->
        width = Enum.at(layout.widths, col_index)
        {next_pdf, _} = draw_cell(row_acc_pdf, cell, row_index, cursor_x, width, layout)
        {next_pdf, cursor_x + width}
      end)

    row_pdf
  end

  defp draw_cell(pdf, cell, row_index, cursor_x, width, layout) do
    row_top = layout.y - row_index * layout.row_height
    row_bottom = row_top - layout.row_height

    # A border is decoration, so in a tagged document it is an artifact rather
    # than untagged content - which would otherwise be read out as noise.
    with_border =
      if layout.border? do
        maybe_artifact(pdf, layout.tag?, fn acc ->
          Tincture.rectangle(acc, cursor_x, row_bottom, width, layout.row_height)
        end)
      else
        pdf
      end

    cell_text = to_string(cell)

    header? = row_index < layout.header_rows
    {cell_tag, cell_opts} = if header?, do: {:th, [scope: :column]}, else: {:td, []}

    # An empty cell is a cell: without its element the row has fewer cells than
    # the others, which veraPDF refuses (ISO 14289-1 clause 7.2, tests 42, 43).
    with_text =
      maybe_tag(with_border, layout.tag?, cell_tag, cell_opts, fn acc ->
        draw_cell_text(acc, cell_text, header?, cursor_x, row_bottom, layout)
      end)

    {with_text, cursor_x + width}
  end

  defp draw_cell_text(pdf, "", _header?, _cursor_x, _row_bottom, _layout), do: pdf

  defp draw_cell_text(pdf, text, header?, cursor_x, row_bottom, layout) do
    y =
      text_baseline_y(
        row_bottom,
        layout.row_height,
        layout.font_size,
        layout.padding,
        layout.valign
      )

    pdf
    |> Tincture.set_font(cell_font(header?, layout), layout.font_size)
    |> Tincture.text_at(cursor_x + layout.padding, y, text)
  end

  defp cell_font(true, layout), do: layout.header_font
  defp cell_font(false, layout), do: layout.font

  # Defaults to tagging only when the caller is already tagging. A table is the
  # one element that most needs structure, but adding it to a document with no
  # other structure produces a tree containing nothing else, which reads worse
  # than no tagging at all.
  defp resolve_tagging(opts, pdf) do
    case Keyword.get(opts, :tag, :auto) do
      :auto -> PDF.tagged?(pdf) or pdf.structure_stack != []
      true -> true
      false -> false
      other -> raise ArgumentError, ":tag must be true, false or :auto, got: #{inspect(other)}"
    end
  end

  defp maybe_tag(pdf, false, _tag, _opts, fun), do: fun.(pdf)
  defp maybe_tag(pdf, true, tag, opts, fun), do: Tincture.tag(pdf, tag, opts, fun)

  defp maybe_artifact(pdf, false, fun), do: fun.(pdf)
  defp maybe_artifact(pdf, true, fun), do: Tincture.artifact(pdf, fun)

  defp normalize_rows([]), do: raise(ArgumentError, "rows must not be empty")

  defp normalize_rows(rows) do
    unless Enum.all?(rows, &is_list/1) do
      raise ArgumentError, "rows must be a list of row lists"
    end

    [first | _] = rows
    column_count = length(first)

    if column_count < 1 do
      raise ArgumentError, "rows must contain at least one column"
    end

    unless Enum.all?(rows, &(length(&1) == column_count)) do
      raise ArgumentError, "all rows must have the same number of columns"
    end

    {rows, column_count}
  end

  # credo:disable-for-next-line Credo.Check.Refactor.FunctionArity
  defp resolve_widths(widths, _rows, column_count, _opts, _padding, _font_size, _context)
       when is_list(widths) do
    unless length(widths) == column_count do
      raise ArgumentError, "column width count must match row column count"
    end

    unless Enum.all?(widths, &(is_number(&1) and &1 > 0)) do
      raise ArgumentError, "column widths must be positive numbers"
    end

    Enum.map(widths, &(&1 * 1.0))
  end

  # credo:disable-for-next-line /^Elixir\.Credo\.Check\.Refactor\.(ABCSize|FunctionArity)$/
  defp resolve_widths(:auto, rows, column_count, opts, padding, font_size, context) do
    fonts = row_fonts(rows, opts)
    min_col_width = Keyword.get(opts, :min_col_width, 20)

    unless is_number(min_col_width) and min_col_width > 0 do
      raise ArgumentError, "min_col_width must be a positive number"
    end

    base_widths =
      0..(column_count - 1)
      |> Enum.map(fn col ->
        max_text_width =
          rows
          |> Enum.zip(fonts)
          |> Enum.reduce(0.0, fn {row, font}, acc ->
            cell = row |> Enum.at(col) |> to_string()
            max(acc, Context.text_width(context, font, font_size, cell))
          end)

        max(max_text_width + padding * 2, min_col_width * 1.0)
      end)

    case Keyword.get(opts, :table_width) do
      nil ->
        base_widths

      value when is_number(value) and value > 0 ->
        total = Enum.sum(base_widths)
        scale = value / total
        Enum.map(base_widths, &(&1 * scale))

      _ ->
        raise ArgumentError, "table_width must be a positive number"
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.FunctionArity
  defp resolve_widths(other, _rows, _column_count, _opts, _padding, _font_size, _context) do
    raise ArgumentError, "unsupported column spec: #{inspect(other)}"
  end

  # The font that the cells of each row are drawn in.
  defp row_fonts(rows, opts) do
    font = Keyword.get(opts, :font, "Helvetica")
    header_font = Keyword.get(opts, :header_font, "Helvetica-Bold")
    header_rows = max(Keyword.get(opts, :header_rows, 0), 0)

    for {_row, index} <- Enum.with_index(rows),
        do: if(index < header_rows, do: header_font, else: font)
  end

  defp resolve_padding(opts) do
    case Keyword.get(opts, :padding, 4) do
      value when is_number(value) and value >= 0 -> value * 1.0
      _ -> raise ArgumentError, "padding must be a non-negative number"
    end
  end

  defp resolve_font_size(opts) do
    case Keyword.get(opts, :font_size, 12) do
      value when is_number(value) and value > 0 -> value * 1.0
      _ -> raise ArgumentError, "font_size must be a positive number"
    end
  end

  defp resolve_row_height(opts, font_size, padding) do
    case Keyword.get(opts, :row_height) do
      nil -> font_size * 1.4 + padding * 2
      value when is_number(value) and value > 0 -> value * 1.0
      _ -> raise ArgumentError, "row_height must be a positive number"
    end
  end

  defp resolve_valign(opts) do
    case Keyword.get(opts, :valign, :top) do
      value when value in [:top, :middle, :bottom] ->
        value

      _ ->
        raise ArgumentError, "valign must be :top, :middle, or :bottom"
    end
  end

  defp text_baseline_y(row_bottom, row_height, font_size, padding, valign) do
    ascender = font_size * 0.8
    descender = font_size * 0.2
    inner_height = max(row_height - 2.0 * padding, 0.0)
    glyph_height = ascender + descender
    slack = max(inner_height - glyph_height, 0.0)

    case valign do
      :top ->
        row_bottom + padding + descender + slack

      :middle ->
        row_bottom + padding + descender + slack / 2.0

      :bottom ->
        row_bottom + padding + descender
    end
  end
end
