defmodule Tincture.Layout.TemplateTest do
  use ExUnit.Case

  import ExUnit.CaptureLog

  alias Tincture.Layout.Box.FlowResult
  alias Tincture.Layout.Template
  alias Tincture.Layout.Template.DocumentResult
  alias Tincture.Layout.Template.RenderResult
  alias Tincture.Typography.RichText

  test "new/1 computes body boxes from page size, margins, columns, and slots" do
    template =
      Template.new(
        page_size: :letter,
        margins: {50, 50, 50, 50},
        columns: 2,
        gutter: 20,
        header_height: 30,
        footer_height: 20
      )

    assert template.page_size == :letter
    assert template.columns == 2

    # Letter width 612, margins 50/50, gutter 20 => each column width 246
    assert template.body_boxes == [
             {50.0, 712.0, 246.0, 642.0},
             {316.0, 712.0, 246.0, 642.0}
           ]
  end

  test "render/4 places header/footer and flows body content across template boxes" do
    rich = RichText.from_plain("one two three four five six", font: "Courier", size: 10)

    template =
      Template.new(page_size: :letter, margins: {50, 50, 50, 50}, columns: 2, gutter: 20)
      |> Template.with_header("Quarterly Report", font: "Helvetica-Bold", size: 14)
      |> Template.with_footer("Page 1", font: "Helvetica", size: 10)

    {pdf, result} =
      Tincture.new()
      |> Tincture.page_size(:letter)
      |> Template.render(template, rich, line_height: 14)

    assert %RenderResult{body_flow: %FlowResult{overflow?: false}} = result

    assert Enum.any?(
             pdf.operations,
             &match?({:text_at, 50.0, 742.0, "Quarterly Report", {"Helvetica-Bold", 14.0}}, &1)
           )

    assert Enum.any?(
             pdf.operations,
             &match?({:text_at, 50.0, 60.0, "Page 1", {"Helvetica", 10.0}}, &1)
           )

    assert Enum.any?(pdf.operations, &match?({:text_at, 50.0, 704.0, "one", {"Courier", 10}}, &1))
  end

  test "render/4 expands page placeholders in header and footer slots" do
    rich = RichText.from_plain("body", font: "Courier", size: 10)

    template =
      Template.new(page_size: :letter, margins: {50, 50, 50, 50}, columns: 1)
      |> Template.with_header("Report {page}/{total}", font: "Helvetica-Bold", size: 12)
      |> Template.with_footer("Page {page}", font: "Helvetica", size: 10)

    {pdf, _result} =
      Tincture.new()
      |> Tincture.page_size(:letter)
      |> Template.render(template, rich, page_number: 3, page_total: 12, line_height: 14)

    assert Enum.any?(
             pdf.operations,
             &match?({:text_at, 50.0, 742.0, "Report 3/12", {"Helvetica-Bold", 12.0}}, &1)
           )

    assert Enum.any?(
             pdf.operations,
             &match?({:text_at, 50.0, 60.0, "Page 3", {"Helvetica", 10.0}}, &1)
           )
  end

  test "render_document/4 paginates overflow text across pages with page placeholders" do
    text = Enum.map_join(1..30, " ", fn idx -> "word#{idx}" end)
    rich = RichText.from_plain(text, font: "Courier", size: 10)

    template =
      Template.new(
        page_size: :letter,
        margins: {50, 50, 50, 50},
        columns: 1,
        header_height: 330,
        footer_height: 330
      )
      |> Template.with_header("Report {page}/{total}", font: "Helvetica-Bold", size: 12)
      |> Template.with_footer("Page {page}", font: "Helvetica", size: 10)

    {pdf, result} =
      Tincture.new()
      |> Tincture.page_size(:letter)
      |> Template.render_document(template, rich,
        page_number_start: 1,
        page_total: 2,
        line_height: 14
      )

    assert %DocumentResult{pages_used: 2, overflow?: false, spill_text: ""} = result
    assert pdf.current_page == 2

    pdf_binary = Tincture.export(pdf)
    content = Tincture.Test.PDFObjects.decoded(pdf_binary)
    assert content =~ "/Count 2"
    assert content =~ "(Report 1/2) Tj"
    assert content =~ "(Report 2/2) Tj"
    assert content =~ "(Page 1) Tj"
    assert content =~ "(Page 2) Tj"
  end

  describe "the size of the pages" do
    @text "one two three four five six seven eight nine ten"

    test "a template without one is made for the size of the document" do
      for {size, width, height} <- [{:a4, 595, 842}, {{300, 200}, 300, 200}] do
        rich = RichText.from_plain("one", font: "Helvetica", size: 10)
        template = Template.new(columns: 2) |> Template.with_header("Head")
        assert %Template{page_size: nil, body_boxes: []} = template

        pdf = Tincture.new() |> Tincture.page_size(size)
        {pdf, _result} = Template.render(pdf, template, rich)

        assert media_boxes(pdf) == [{width, height}]

        assert [{:text_at, 50.0, head, "Head", _}, {:text_at, 50.0, top, "one", _}] =
                 pdf.operations

        assert_in_delta head, height - 50, 1.0e-9
        assert_in_delta top, height - 50 - 30 - 8, 1.0e-9

        given = Template.new(columns: 2, page_size: size) |> Template.with_header("Head")
        {same, _result} = Template.render(Tincture.new(), given, rich)
        assert same.operations == pdf.operations
      end
    end

    test "a template with one gives it to the pages it draws on, and to no others" do
      rich = RichText.from_plain(@text, font: "Helvetica", size: 10)
      template = Template.new(page_size: {200, 120}, margins: {10, 10, 10, 10})
      narrow = Template.new(page_size: {60, 130}, margins: {10, 10, 10, 10})

      {pdf, %{pages_used: 1}} =
        Tincture.new() |> Tincture.add_page() |> Template.render_document(template, rich)

      {pdf, %{pages_used: 2}} =
        pdf |> Tincture.add_page() |> Template.render_document(narrow, rich)

      pdf = pdf |> Tincture.add_page() |> Tincture.page_size(:letter)
      assert media_boxes(pdf) == [{612, 792}, {200, 120}, {60, 130}, {60, 130}, {612, 792}]
    end

    test "a figure's :bbox is held to the page it is on" do
      template = Template.new(page_size: {200, 120}, margins: {10, 10, 10, 10})
      rich = RichText.from_plain("one", font: "Helvetica", size: 10)
      {pdf, _result} = Template.render(Tincture.new(), template, rich)
      figure = &Tincture.tag(&1, :figure, [alt: "A", bbox: {0, 0, 300, 100}], fn pdf -> pdf end)

      assert_raise ArgumentError, ~r/outside the page's MediaBox \[0 0 200 120\]/, fn ->
        figure.(pdf)
      end

      assert %Tincture.PDF{} = pdf |> Tincture.add_page() |> figure.()
    end

    test "in XML, a document without page_size takes the size of the PDF" do
      xml = ~s(<document><body font="Helvetica" size="10">one</body></document>)
      assert {:ok, %Template{page_size: nil}, _body} = Template.parse_xml(xml)
      assert {:ok, pdf, _result} = Template.render_xml_document(Tincture.new(), xml)
      assert media_boxes(pdf) == [{595, 842}]
    end

    defp media_boxes(pdf) do
      ~r|/MediaBox \[0 0 (\d+) (\d+)\]|
      |> Regex.scan(Tincture.export(pdf), capture: :all_but_first)
      |> Enum.map(fn [w, h] -> {String.to_integer(w), String.to_integer(h)} end)
    end
  end

  test "render_document/4 stops after a page on which no line fits" do
    rich = RichText.from_plain("one two", font: "Helvetica", size: 24)
    template = Template.new(page_size: {200, 120}, margins: {10, 10, 30, 30})

    {pdf, result} = Template.render_document(Tincture.new(), template, rich)

    assert %DocumentResult{pages_used: 1, overflow?: true, spill_text: "one two"} = result
    assert Tincture.PDF.page_numbers(pdf) == [1]
  end

  test "parse_xml/1 builds template layout and body rich text from XML" do
    xml = """
    <document page_size="letter" margins="40,45,50,55" columns="2" gutter="18">
      <header font="Helvetica-Bold" size="13">Invoice {page}/{total}</header>
      <footer font="Helvetica" size="9">Page {page}</footer>
      <body font="Courier" size="11">Line one line two</body>
    </document>
    """

    assert {:ok, template, rich} = Template.parse_xml(xml)
    assert template.page_size == :letter
    assert template.columns == 2
    assert template.gutter == 18.0
    assert template.margins == %{left: 40.0, right: 45.0, top: 50.0, bottom: 55.0}
    assert template.header.text == "Invoice {page}/{total}"
    assert template.footer.text == "Page {page}"
    assert [%{text: "Line one line two", font: "Courier", size: 11.0}] = rich.runs
  end

  test "render_xml_document/3 composes XML template into a rendered document" do
    xml = """
    <document page_size="letter" margins="50,50,50,50" columns="1" gutter="20">
      <header font="Helvetica-Bold" size="12">Report {page}/{total}</header>
      <footer font="Helvetica" size="10">p.{page}</footer>
      <body font="Courier" size="10">one two three four five six seven eight</body>
    </document>
    """

    assert {:ok, pdf, %DocumentResult{} = result} =
             Tincture.new()
             |> Tincture.page_size(:letter)
             |> Template.render_xml_document(xml,
               page_number_start: 1,
               page_total: 1,
               line_height: 14
             )

    assert result.pages_used == 1
    assert result.overflow? == false

    pdf_binary = Tincture.export(pdf)
    content = Tincture.Test.PDFObjects.decoded(pdf_binary)
    assert content =~ "(Report 1/1) Tj"
    assert content =~ "(p.1) Tj"
    assert content =~ "(one) Tj"
  end

  test "parse_xml/1 returns :invalid_xml for malformed XML" do
    xml = "<document><body>broken"

    capture_log(fn ->
      assert {:error, :invalid_xml} = Template.parse_xml(xml)
    end)
  end

  test "parse_xml/1 returns :missing_body when body node is absent" do
    xml = """
    <document page_size="letter" margins="50,50,50,50" columns="1" gutter="20">
      <header font="Helvetica-Bold" size="12">Report</header>
    </document>
    """

    assert {:error, :missing_body} = Template.parse_xml(xml)
  end

  test "render_xml_document/3 propagates XML attribute validation errors" do
    xml = """
    <document page_size="letter" margins="50,50,50,50" columns="1" gutter="20">
      <body font="Courier" size="-1">one two</body>
    </document>
    """

    assert {:error, {:invalid_body_size, "-1"}} =
             Tincture.new()
             |> Tincture.page_size(:letter)
             |> Template.render_xml_document(xml)
  end
end
