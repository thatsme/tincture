defmodule Tincture.Layout.Template do
  @moduledoc """
  Page templates: margins, columns, headers, footers and pagination.

  A template describes the shape of a page once; `render_document/4` then
  flows text through as many copies of it as the content needs, numbering them
  as it goes.

      template =
        Template.new(margins: {50, 50, 50, 50}, columns: 2)
        |> Template.with_header("Quarterly Report", size: 14)
        |> Template.with_footer("Page {page} of {total}")

      {pdf, result} = Template.render_document(Tincture.new(), template, rich_text)

  The pages have the size of the document, which `Tincture.page_size/2` sets,
  unless the template is given a `:page_size`: then the pages it draws on get that
  one.

  `{page}` and `{total}` in a header or footer are substituted per page. When
  the total is not supplied it resolves to each page's own number, because the
  real total is not known until pagination finishes — pass `:page_total`
  explicitly if the document's length is known in advance.

  `render_document/4` stops at `:max_pages` (50 by default) and reports what
  did not fit, so runaway content cannot generate an unbounded document.

  ## XML templates

  `parse_xml/1` and `render_xml_document/3` build the same thing from markup,
  for cases where the layout is authored outside the code:

      <document page_size="a4" margins="50,50,50,50" columns="2">
        <header font="Helvetica-Bold" size="14">Quarterly Report</header>
        <footer size="9">Page {page} of {total}</footer>
        <body font="Times-Roman" size="11">...</body>
      </document>
  """

  alias Tincture.Font.Context
  alias Tincture.Layout.Box
  alias Tincture.Layout.Box.FlowResult
  alias Tincture.Layout.Flow
  alias Tincture.PDF
  alias Tincture.PDF.Ops
  alias Tincture.PDF.Page
  alias Tincture.Typography.RichText

  # The keys each function reads; any other warns (W11). render/4 reads its
  # page keys and passes the rest to Box.flow_across_boxes/4; render_document/4
  # reads its own and sets render/4's page keys itself, so a :page_number it
  # is given is never read.
  @new_options [:page_size, :margins, :columns, :gutter, :header_height, :footer_height]
  @slot_options [:font, :size, :height]

  defp render_options, do: [:page_number, :page_total | Box.flow_options()]

  defp document_options,
    do: [:page_number_start, :max_pages, :page_total | Box.flow_options()]

  @type margin_tuple :: {number(), number(), number(), number()}
  @type box :: {float(), float(), float(), float()}

  defmodule Slot do
    @moduledoc """
    A header or footer: its text, font and size.
    """

    @type t :: %__MODULE__{
            text: String.t(),
            font: String.t(),
            size: float()
          }

    defstruct text: "",
              font: "Helvetica",
              size: 10.0
  end

  defmodule RenderResult do
    @moduledoc """
    The outcome of rendering one templated page.
    """

    @type t :: %__MODULE__{
            body_flow: FlowResult.t(),
            overflow?: boolean(),
            spill_text: String.t()
          }

    defstruct body_flow: %FlowResult{},
              overflow?: false,
              spill_text: ""
  end

  defmodule DocumentResult do
    @moduledoc """
    The outcome of a paginated render.

    `pages_used` is how many pages were produced. `overflow?` is true when text
    was left over, after `:max_pages` pages or after a page whose body is too low
    for a line, and `spill_text` holds what never made it onto a page.
    """

    @type t :: %__MODULE__{
            page_results: [RenderResult.t()],
            pages_used: non_neg_integer(),
            overflow?: boolean(),
            spill_text: String.t()
          }

    defstruct page_results: [],
              pages_used: 0,
              overflow?: false,
              spill_text: ""
  end

  @type t :: %__MODULE__{
          page_size: PDF.page_size() | nil,
          margins: %{left: float(), right: float(), top: float(), bottom: float()},
          columns: pos_integer(),
          gutter: float(),
          header_height: float(),
          footer_height: float(),
          body_boxes: [box()],
          header: Slot.t() | nil,
          footer: Slot.t() | nil
        }

  defstruct page_size: nil,
            margins: %{left: 50.0, right: 50.0, top: 50.0, bottom: 50.0},
            columns: 1,
            gutter: 20.0,
            header_height: 30.0,
            footer_height: 20.0,
            body_boxes: [],
            header: nil,
            footer: nil

  @type option ::
          {:page_size, PDF.page_size()}
          | {:margins, margin_tuple()}
          | {:columns, pos_integer()}
          | {:gutter, number()}
          | {:header_height, number()}
          | {:footer_height, number()}

  @type slot_option :: {:font, String.t()} | {:size, number()} | {:height, number()}
  @type render_option ::
          Box.option() | {:page_number, pos_integer()} | {:page_total, pos_integer()}
  @type document_option ::
          Box.option()
          | {:page_number_start, pos_integer()}
          | {:page_total, pos_integer()}
          | {:max_pages, pos_integer()}

  @type xml_error ::
          :invalid_xml
          | :missing_body
          | {:invalid_page_size, String.t()}
          | {:invalid_margins, String.t()}
          | {:invalid_columns, String.t()}
          | {:invalid_gutter, String.t()}
          | {:invalid_slot_size, String.t()}
          | {:invalid_slot_height, String.t()}
          | {:invalid_body_size, String.t()}

  @doc """
  Build a page template.

  The body area is the page inside the margins, less the header and footer
  heights, divided into `:columns` equal columns separated by `:gutter`.

  ## Options

    * `:page_size` — `:letter`, `:a4`, `:legal` or `{width, height}` in points.
      The pages that the template draws on get this size, whatever the size of
      the document is. Without it, they have the size of the document, and
      `body_boxes` is empty, since the size is not known until the template
      draws.
    * `:margins` — `{left, right, top, bottom}` in points. Defaults to `50` on
      every side.
    * `:columns` — a positive integer. Defaults to `1`.
    * `:gutter` — space between columns. Defaults to `20`.
    * `:header_height` — space reserved below the top margin. Defaults to `30`.
    * `:footer_height` — space reserved above the bottom margin. Defaults to
      `20`.

  Raises `ArgumentError` for an invalid value.
  """
  @spec new([option()]) :: t()
  def new(opts \\ []) when is_list(opts) do
    Tincture.Options.warn_unknown(opts, "Tincture.Layout.Template.new/1", @new_options)
    page_size = Keyword.get(opts, :page_size)
    margins = normalize_margins(Keyword.get(opts, :margins, {50, 50, 50, 50}))
    columns = normalize_columns(Keyword.get(opts, :columns, 1))
    gutter = normalize_non_negative(Keyword.get(opts, :gutter, 20), :gutter)
    header_height = normalize_non_negative(Keyword.get(opts, :header_height, 30), :header_height)
    footer_height = normalize_non_negative(Keyword.get(opts, :footer_height, 20), :footer_height)

    body_boxes =
      build_body_boxes(page_size, margins, columns, gutter, header_height, footer_height)

    %__MODULE__{
      page_size: page_size,
      margins: margins,
      columns: columns,
      gutter: gutter,
      header_height: header_height,
      footer_height: footer_height,
      body_boxes: body_boxes
    }
  end

  @doc """
  Set the running header, drawn at the top margin of every page.

  `{page}` and `{total}` in `text` are replaced per page; see the module
  documentation.

  ## Options

    * `:font` — defaults to `"Helvetica-Bold"`.
    * `:size` — defaults to `12`.
    * `:height` — replaces the template's header height, which moves the top of
      the body area.
  """
  @spec with_header(t(), String.t(), [slot_option()]) :: t()
  def with_header(%__MODULE__{} = template, text, opts \\ [])
      when is_binary(text) and is_list(opts) do
    Tincture.Options.warn_unknown(opts, "Tincture.Layout.Template.with_header/3", @slot_options)

    slot = %Slot{
      text: text,
      font: Keyword.get(opts, :font, "Helvetica-Bold"),
      size: normalize_positive(Keyword.get(opts, :size, 12), :size)
    }

    header_height =
      case Keyword.get(opts, :height) do
        nil -> template.header_height
        value -> normalize_non_negative(value, :height)
      end

    update_layout(%{template | header: slot, header_height: header_height})
  end

  @doc """
  Set the running footer, drawn just above the bottom margin of every page.

  `{page}` and `{total}` in `text` are replaced per page; see the module
  documentation.

  ## Options

    * `:font` — defaults to `"Helvetica"`.
    * `:size` — defaults to `10`.
    * `:height` — replaces the template's footer height, which moves the bottom
      of the body area. Without it, the footer height is at least 1.8 times
      `:size`.
  """
  @spec with_footer(t(), String.t(), [slot_option()]) :: t()
  def with_footer(%__MODULE__{} = template, text, opts \\ [])
      when is_binary(text) and is_list(opts) do
    Tincture.Options.warn_unknown(opts, "Tincture.Layout.Template.with_footer/3", @slot_options)

    slot = %Slot{
      text: text,
      font: Keyword.get(opts, :font, "Helvetica"),
      size: normalize_positive(Keyword.get(opts, :size, 10), :size)
    }

    # The text stands on a baseline its size above the margin, and the body ends
    # above it.
    footer_height =
      case Keyword.get(opts, :height) do
        nil -> max(template.footer_height, 1.8 * slot.size)
        value -> normalize_non_negative(value, :height)
      end

    update_layout(%{template | footer: slot, footer_height: footer_height})
  end

  @doc """
  Render one page of the template onto the current page.

  Draws the header and footer, then flows `rich_text` through the body columns
  with `Tincture.Layout.Box.flow_across_boxes/4`. No page is added. Returns a
  `RenderResult` whose `spill_text` holds what did not fit.

  In a tagged document the header and footer are marked as artifacts, so a
  reader does not announce them on every page, and as a running header and
  footer, which PDF/UA-1 clause 7.8 asks for.

  ## Options

  Takes the options of `Tincture.Layout.Box.flow_text/7`, plus:

    * `:page_number` — the number substituted for `{page}`. Defaults to `1`.
    * `:page_total` — the number substituted for `{total}`. Defaults to
      `:page_number`.
  """
  @spec render(PDF.t(), t(), RichText.t(), [render_option()]) :: {PDF.t(), RenderResult.t()}
  def render(%PDF{} = pdf, %__MODULE__{} = template, %RichText{} = rich_text, opts \\ [])
      when is_list(opts) do
    Tincture.Options.warn_unknown(opts, "Tincture.Layout.Template.render/4", render_options())

    Ops.check_missing_glyphs(fn ->
      flow = Flow.new(rich_text, Context.from_pdf(pdf))
      {next_pdf, result, _rest} = draw_page(pdf, template, flow, opts)
      {next_pdf, result}
    end)
  end

  # credo:disable-for-next-line Credo.Check.Refactor.ABCSize
  defp draw_page(pdf, template, flow, opts) do
    page_number = normalize_positive_integer(Keyword.get(opts, :page_number, 1), :page_number)

    page_total =
      normalize_positive_integer(Keyword.get(opts, :page_total, page_number), :page_total)

    flow_opts = Tincture.Options.known(opts, Box.flow_options())

    pdf = if size = template.page_size, do: PDF.resize_current_page(pdf, size), else: pdf
    template = sized_for(template, pdf)
    {_page_width, page_height} = Page.media_box(template.page_size)

    # A running header and a page number are furniture: they repeat on every
    # page and say nothing about the document's content. In a tagged document
    # they must be artifacts, or a reader announces "Quarterly Report, page 4
    # of 12" before every page of actual text. The body is not marked here -
    # it flows through Box, which tags itself.
    tagging? = resolve_tagging(opts, pdf)

    with_header =
      case template.header do
        nil ->
          pdf

        %Slot{} = slot ->
          maybe_artifact(pdf, tagging?, :header, fn acc ->
            acc
            |> Tincture.set_font(slot.font, slot.size)
            |> Tincture.text_at(
              template.margins.left,
              page_height - template.margins.top,
              expand_slot_text(slot.text, page_number, page_total)
            )
          end)
      end

    with_footer =
      case template.footer do
        nil ->
          with_header

        %Slot{} = slot ->
          maybe_artifact(with_header, tagging?, :footer, fn acc ->
            acc
            |> Tincture.set_font(slot.font, slot.size)
            |> Tincture.text_at(
              template.margins.left,
              template.margins.bottom + slot.size,
              expand_slot_text(slot.text, page_number, page_total)
            )
          end)
      end

    {rendered_pdf, flow_result, rest} =
      Box.draw_across_boxes(with_footer, flow, template.body_boxes, flow_opts)

    result = %RenderResult{
      body_flow: flow_result,
      overflow?: flow_result.overflow?,
      spill_text: flow_result.spill_text
    }

    {rendered_pdf, result, rest}
  end

  # Mirrors `Tincture.Layout.Box` and `Tincture.Layout.Table`: mark up only when
  # the caller is already tagging.
  defp resolve_tagging(opts, pdf) do
    case Keyword.get(opts, :tag, :auto) do
      :auto -> PDF.tagged?(pdf) or pdf.structure_stack != []
      true -> true
      false -> false
      other -> raise ArgumentError, ":tag must be true, false or :auto, got: #{inspect(other)}"
    end
  end

  defp maybe_artifact(pdf, false, _type, fun), do: fun.(pdf)
  defp maybe_artifact(pdf, true, type, fun), do: Tincture.artifact(pdf, [type: type], fun)

  @doc """
  Render `rich_text` across as many pages of the template as it needs.

  The first page is rendered onto the current page; each further page is added
  with `Tincture.add_page/1`. Rendering stops when the text is used up, after
  `:max_pages` pages, or after a page whose body is too low for a line.

  Returns a `DocumentResult` with one `RenderResult` per page, the number of
  pages used, and in `spill_text` whatever was left when it stopped.

  ## Options

  Takes the options of `Tincture.Layout.Box.flow_text/7`, plus:

    * `:page_number_start` — the `{page}` number of the first page. Defaults to
      the document's current page number.
    * `:page_total` — the number substituted for `{total}`. Without it, each
      page's `{total}` is that page's own number.
    * `:max_pages` — defaults to `50`.
  """
  @spec render_document(PDF.t(), t(), RichText.t(), [document_option()]) ::
          {PDF.t(), DocumentResult.t()}
  def render_document(%PDF{} = pdf, %__MODULE__{} = template, %RichText{} = rich_text, opts \\ [])
      when is_list(opts) do
    Tincture.Options.warn_unknown(
      opts,
      "Tincture.Layout.Template.render_document/4",
      document_options()
    )

    Ops.check_missing_glyphs(fn -> draw_document(pdf, template, rich_text, opts) end)
  end

  # credo:disable-for-next-line Credo.Check.Refactor.ABCSize
  defp draw_document(pdf, template, rich_text, opts) do
    page_number_start =
      normalize_positive_integer(
        Keyword.get(opts, :page_number_start, pdf.current_page),
        :page_number_start
      )

    max_pages = normalize_positive_integer(Keyword.get(opts, :max_pages, 50), :max_pages)
    page_total = Keyword.get(opts, :page_total)
    _ = page_total

    flow = Flow.new(rich_text, Context.from_pdf(pdf))
    flow_opts = Tincture.Options.known(opts, Box.flow_options())

    {final_pdf, rest, page_results} =
      Enum.reduce_while(0..(max_pages - 1), {pdf, flow, []}, fn idx, {pdf, flow, results} ->
        {pdf, flow} =
          if idx == 0, do: {pdf, flow}, else: {Tincture.add_page(pdf), flow}

        page_number = page_number_start + idx

        page_opts =
          flow_opts
          |> Keyword.put(:page_number, page_number)
          |> Keyword.put(:page_total, normalize_page_total(page_total, page_number))

        {pdf, result, rest} = draw_page(pdf, template, flow, page_opts)

        results = [result | results]

        cond do
          not result.overflow? -> {:halt, {pdf, nil, results}}
          drew_lines?(result) -> {:cont, {pdf, rest, results}}
          # No box holds a line of this text, and the next page has the same.
          true -> {:halt, {pdf, rest, results}}
        end
      end)

    spill_text = if rest, do: Flow.text(rest), else: ""

    result = %DocumentResult{
      page_results: Enum.reverse(page_results),
      pages_used: length(page_results),
      overflow?: spill_text != "",
      spill_text: spill_text
    }

    {final_pdf, result}
  end

  defp drew_lines?(%RenderResult{body_flow: %{box_results: boxes}}),
    do: Enum.any?(boxes, &(&1.lines != []))

  @doc """
  Build a template and its body text from an XML document.

  The format is shown in the module documentation. `<document>` carries
  `page_size`, `margins`, `columns` and `gutter`, each with the default that
  `new/1` has for it; `<header>` and `<footer>` are optional and carry `font`, `size` and `height`; `<body>` is required and
  carries `font` and `size`. The body is read as plain text in a single style.

  Returns `{:ok, template, rich_text}`, or `{:error, reason}` for malformed XML,
  a missing `<body>`, or an attribute that does not parse — see `t:xml_error/0`.

  ## Non-ASCII characters

  A non-ASCII character written literally in the XML, such as `é` or `✓`, is
  rejected with `{:error, :invalid_xml}`, with or without an
  `encoding="UTF-8"` declaration, and the XML parser logs the error. A numeric
  character reference parses: `caf&#233;` reads as "café". Writing every
  non-ASCII character as a reference is the workaround.
  """
  @spec parse_xml(String.t()) :: {:ok, t(), RichText.t()} | {:error, xml_error()}
  def parse_xml(xml) when is_binary(xml) do
    with {:ok, doc} <- parse_xml_doc(xml),
         {:ok, template} <- parse_xml_template(doc),
         {:ok, body} <- parse_xml_body(doc) do
      {:ok, template, body}
    end
  end

  @doc """
  Parse an XML template with `parse_xml/1` and render it with
  `render_document/4`.

  Returns `{:ok, pdf, result}`, or the error from `parse_xml/1`. Takes the same
  options as `render_document/4`.
  """
  @spec render_xml_document(PDF.t(), String.t(), [document_option()]) ::
          {:ok, PDF.t(), DocumentResult.t()} | {:error, xml_error()}
  def render_xml_document(%PDF{} = pdf, xml, opts \\ []) when is_binary(xml) and is_list(opts) do
    Tincture.Options.warn_unknown(
      opts,
      "Tincture.Layout.Template.render_xml_document/3",
      document_options()
    )

    opts = Tincture.Options.known(opts, document_options())

    with {:ok, template, body} <- parse_xml(xml) do
      {rendered_pdf, result} = render_document(pdf, template, body, opts)
      {:ok, rendered_pdf, result}
    end
  end

  defp update_layout(%__MODULE__{} = template) do
    boxes =
      build_body_boxes(
        template.page_size,
        template.margins,
        template.columns,
        template.gutter,
        template.header_height,
        template.footer_height
      )

    %{template | body_boxes: boxes}
  end

  # A template without a page size, made for the page it draws on.
  defp sized_for(%__MODULE__{page_size: nil} = template, pdf),
    do: update_layout(%{template | page_size: PDF.size_of_page(pdf, pdf.current_page)})

  defp sized_for(template, _pdf), do: template

  defp build_body_boxes(nil, _margins, _columns, _gutter, _header_height, _footer_height), do: []

  defp build_body_boxes(page_size, margins, columns, gutter, header_height, footer_height) do
    {page_width, page_height} = Page.media_box(page_size)
    available_width = page_width - margins.left - margins.right - gutter * (columns - 1)
    column_width = available_width / columns
    body_top = page_height - margins.top - header_height
    body_bottom = margins.bottom + footer_height
    body_height = max(body_top - body_bottom, 0.0)

    0..(columns - 1)
    |> Enum.map(fn idx ->
      x = margins.left + idx * (column_width + gutter)
      {x * 1.0, body_top * 1.0, column_width * 1.0, body_height * 1.0}
    end)
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp normalize_margins({left, right, top, bottom})
       when is_number(left) and is_number(right) and is_number(top) and is_number(bottom) and
              left >= 0 and right >= 0 and top >= 0 and bottom >= 0 do
    %{left: left * 1.0, right: right * 1.0, top: top * 1.0, bottom: bottom * 1.0}
  end

  defp normalize_margins(other), do: raise(ArgumentError, "invalid margins: #{inspect(other)}")

  defp normalize_columns(value) when is_integer(value) and value > 0, do: value
  defp normalize_columns(_other), do: raise(ArgumentError, "columns must be a positive integer")

  defp normalize_non_negative(value, _field) when is_number(value) and value >= 0, do: value * 1.0
  defp normalize_non_negative(_value, field), do: raise(ArgumentError, "#{field} must be >= 0")

  defp normalize_positive(value, _field) when is_number(value) and value > 0, do: value * 1.0
  defp normalize_positive(_value, field), do: raise(ArgumentError, "#{field} must be > 0")

  defp normalize_positive_integer(value, _field) when is_integer(value) and value > 0, do: value
  defp normalize_positive_integer(_value, field), do: raise(ArgumentError, "#{field} must be > 0")

  defp expand_slot_text(text, page_number, page_total) do
    text
    |> String.replace("{page}", Integer.to_string(page_number))
    |> String.replace("{total}", Integer.to_string(page_total))
  end

  defp normalize_page_total(nil, page_number), do: page_number

  defp normalize_page_total(value, _page_number) do
    normalize_positive_integer(value, :page_total)
  end

  defp parse_xml_doc(xml) do
    {doc, _rest} = :erlang.apply(:xmerl_scan, :string, [String.to_charlist(xml)])
    {:ok, doc}
  rescue
    _ -> {:error, :invalid_xml}
  catch
    _, _ -> {:error, :invalid_xml}
  end

  defp parse_xml_template(doc) do
    with {:ok, page_size} <- parse_page_size_attr(xpath_string(doc, "/document/@page_size")),
         {:ok, margins} <- parse_margins_attr(xpath_string(doc, "/document/@margins")),
         {:ok, columns} <- parse_columns_attr(xpath_string(doc, "/document/@columns")),
         {:ok, gutter} <- parse_gutter_attr(xpath_string(doc, "/document/@gutter")),
         {:ok, template} <-
           {:ok,
            new(
              page_size: page_size,
              margins: margins,
              columns: columns,
              gutter: gutter
            )},
         {:ok, with_header} <- parse_header_slot(template, doc) do
      parse_footer_slot(with_header, doc)
    end
  end

  defp parse_header_slot(template, doc) do
    if xpath_count(doc, "/document/header") > 0 do
      header_text = xpath_string(doc, "/document/header")

      header_font =
        default_if_blank(xpath_string(doc, "/document/header/@font"), "Helvetica-Bold")

      with {:ok, header_size} <-
             parse_slot_size_attr(xpath_string(doc, "/document/header/@size"), 12.0),
           {:ok, header_height} <-
             parse_slot_height_attr(xpath_string(doc, "/document/header/@height")) do
        header_opts = maybe_put_slot_height([font: header_font, size: header_size], header_height)
        {:ok, with_header(template, header_text, header_opts)}
      end
    else
      {:ok, template}
    end
  end

  defp parse_footer_slot(template, doc) do
    if xpath_count(doc, "/document/footer") > 0 do
      footer_text = xpath_string(doc, "/document/footer")
      footer_font = default_if_blank(xpath_string(doc, "/document/footer/@font"), "Helvetica")

      with {:ok, footer_size} <-
             parse_slot_size_attr(xpath_string(doc, "/document/footer/@size"), 10.0),
           {:ok, footer_height} <-
             parse_slot_height_attr(xpath_string(doc, "/document/footer/@height")) do
        footer_opts = maybe_put_slot_height([font: footer_font, size: footer_size], footer_height)
        {:ok, with_footer(template, footer_text, footer_opts)}
      end
    else
      {:ok, template}
    end
  end

  defp parse_xml_body(doc) do
    if xpath_count(doc, "/document/body") == 0 do
      {:error, :missing_body}
    else
      text = xpath_string(doc, "/document/body")
      font = default_if_blank(xpath_string(doc, "/document/body/@font"), "Helvetica")

      case parse_body_size_attr(xpath_string(doc, "/document/body/@size")) do
        {:ok, size} ->
          {:ok, RichText.from_plain(text, font: font, size: size)}

        {:error, _} = error ->
          error
      end
    end
  end

  defp xpath_string(doc, path) do
    expression = String.to_charlist("string(#{path})")

    case :erlang.apply(:xmerl_xpath, :string, [expression, doc]) do
      {:xmlObj, :string, value} -> List.to_string(value)
      _ -> ""
    end
  end

  defp xpath_count(doc, path) do
    expression = String.to_charlist("count(#{path})")

    case :erlang.apply(:xmerl_xpath, :string, [expression, doc]) do
      {:xmlObj, :number, value} when is_number(value) -> trunc(value)
      _ -> 0
    end
  end

  defp parse_page_size_attr(""), do: {:ok, nil}

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp parse_page_size_attr(value) do
    downcased = String.downcase(String.trim(value))

    case downcased do
      "a4" ->
        {:ok, :a4}

      "letter" ->
        {:ok, :letter}

      "legal" ->
        {:ok, :legal}

      _ ->
        case parse_number_list(downcased, 2) do
          {:ok, [w, h]} when w > 0 and h > 0 -> {:ok, {w, h}}
          _ -> {:error, {:invalid_page_size, value}}
        end
    end
  end

  defp parse_margins_attr(""), do: {:ok, {50.0, 50.0, 50.0, 50.0}}

  defp parse_margins_attr(value) do
    case parse_number_list(value, 4) do
      {:ok, [left, right, top, bottom]}
      when left >= 0 and right >= 0 and top >= 0 and bottom >= 0 ->
        {:ok, {left, right, top, bottom}}

      _ ->
        {:error, {:invalid_margins, value}}
    end
  end

  defp parse_columns_attr(""), do: {:ok, 1}

  defp parse_columns_attr(value) do
    with {:ok, number} <- parse_integer(value),
         true <- number > 0 do
      {:ok, number}
    else
      _ -> {:error, {:invalid_columns, value}}
    end
  end

  defp parse_gutter_attr(""), do: {:ok, 20.0}

  defp parse_gutter_attr(value) do
    with {:ok, number} <- parse_float(value),
         true <- number >= 0 do
      {:ok, number}
    else
      _ -> {:error, {:invalid_gutter, value}}
    end
  end

  defp parse_body_size_attr(""), do: {:ok, 12.0}

  defp parse_body_size_attr(value) do
    with {:ok, number} <- parse_float(value),
         true <- number > 0 do
      {:ok, number}
    else
      _ -> {:error, {:invalid_body_size, value}}
    end
  end

  defp parse_slot_size_attr(value, default) do
    case value do
      "" ->
        {:ok, default}

      _ ->
        case parse_float(value) do
          {:ok, number} when number > 0 -> {:ok, number}
          _ -> {:error, {:invalid_slot_size, value}}
        end
    end
  end

  defp parse_slot_height_attr(value) do
    case value do
      "" ->
        {:ok, nil}

      _ ->
        case parse_float(value) do
          {:ok, number} when number >= 0 -> {:ok, number}
          _ -> {:error, {:invalid_slot_height, value}}
        end
    end
  end

  defp maybe_put_slot_height(opts, nil), do: opts
  defp maybe_put_slot_height(opts, height), do: Keyword.put(opts, :height, height)

  defp parse_number_list(value, expected_count) do
    parts =
      value
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    if length(parts) == expected_count do
      parts
      |> Enum.map(&parse_float/1)
      |> Enum.reduce_while({:ok, []}, fn
        {:ok, number}, {:ok, acc} -> {:cont, {:ok, acc ++ [number]}}
        _error, _acc -> {:halt, :error}
      end)
      |> case do
        {:ok, numbers} -> {:ok, numbers}
        :error -> :error
      end
    else
      :error
    end
  end

  defp parse_integer(value) do
    case Integer.parse(String.trim(value)) do
      {number, ""} -> {:ok, number}
      _ -> :error
    end
  end

  defp parse_float(value) do
    trimmed = String.trim(value)

    case Float.parse(trimmed) do
      {number, ""} ->
        {:ok, number}

      _ ->
        case Integer.parse(trimmed) do
          {number, ""} -> {:ok, number * 1.0}
          _ -> :error
        end
    end
  end

  defp default_if_blank("", default), do: default
  defp default_if_blank(value, _default), do: value
end
