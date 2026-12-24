defmodule Tincture.Layout.FlowedStructureTest do
  # The structure elements of text that flows through boxes and pages.
  use ExUnit.Case, async: true

  alias Tincture.Layout.{Box, Template}
  alias Tincture.PDF
  alias Tincture.PDF.Structure
  alias Tincture.Typography.RichText

  @text "one two three four five six\nseven eight nine\n\nten eleven twelve thirteen fourteen"

  test "each paragraph in a box is a P" do
    {pdf, _result} = Box.flow_text(Tincture.new(), 50, 700, 60, 400, rich(@text), tag: true)

    assert [%{tag: :p}, %{tag: :p}, %{tag: :p}] = pdf.structure_tree
    assert Enum.map(pdf.structure_tree, &words(pdf, &1)) == paragraphs(@text)
  end

  test "a paragraph is one P over several boxes and pages, inside the element that is open" do
    :rand.seed(:exsss, {8, 8, 8})

    for _ <- 1..60 do
      text =
        Enum.map_join(1..Enum.random(20..150), "", fn i ->
          "w#{i}" <> Enum.random([" ", " ", " ", " ", " ", "\n"])
        end)

      template =
        Template.new(
          page_size: {Enum.random([90, 140, 200]), Enum.random([70, 110])},
          margins: {10, 10, 10, 10},
          gutter: 10,
          header_height: 15,
          footer_height: 0,
          columns: Enum.random([1, 2])
        )
        |> Template.with_header("head", size: 8)

      pdf =
        Tincture.tag(Tincture.new(), :section, fn pdf ->
          {pdf, %{overflow?: false}} = Template.render_document(pdf, template, rich(text))
          pdf
        end)

      assert [%{tag: :section, kids: elements}] = pdf.structure_tree
      assert Enum.map(elements, & &1.tag) |> Enum.uniq() == [:p]
      assert Enum.map(elements, &words(pdf, &1)) == paragraphs(text)
      assert_every_number_owned_once(pdf)
    end
  end

  test "content on another page than the first says which, and leads back to its element" do
    boxes = [{50, 700, 60, 13}, {150, 700, 60, 13}]
    text = rich("one two three four five six seven eight nine ten")

    pdf =
      Tincture.tag(Tincture.new(), :document, fn pdf ->
        template =
          Template.new(
            page_size: {90, 40},
            margins: {10, 10, 5, 5},
            header_height: 0,
            footer_height: 0
          )

        {pdf, _result} = Box.flow_across_boxes(pdf, text, boxes)
        {pdf, _result} = Template.render_document(Tincture.add_page(pdf), template, text)
        pdf
      end)

    assert [%{kids: [first, second]}] = pdf.structure_tree
    assert [{1, 0}, {1, 1}] = Structure.content(first)
    assert [{2, 0}, {3, 0} | _] = Structure.content(second)

    objects =
      ~r|(\d+) 0 obj\n(.*?)\nendobj|s
      |> Regex.scan(Tincture.export(pdf, enforce: false, compress: false))
      |> Map.new(fn [_all, id, body] -> {String.to_integer(id), body} end)

    [p1, p2] = for {_id, body} <- Enum.sort(objects), body =~ "/S /P ", do: body
    assert p1 =~ "/K [0 1]"

    assert [_, page] =
             Regex.run(~r|/Pg \d+ 0 R /K \[0 << /Type /MCR /Pg (\d+) 0 R /MCID 0 >>|, p2)

    assert objects[String.to_integer(page)] =~ "/Type /Page "
    refute p2 =~ "/Pg #{page} 0 R /K"
  end

  test "another tag holds the text as a whole, an artifact and a figure one box" do
    boxes = [{50, 700, 60, 26}, {150, 700, 60, 26}, {250, 700, 60, 400}]
    flow = &Box.flow_across_boxes(Tincture.new(), rich(@text), boxes, tag: true, tag_as: &1)

    assert {%{structure_tree: [%{tag: :h2} = heading]} = pdf, _result} = flow.(:h2)
    assert length(Structure.content(heading)) == 3
    assert words(pdf, heading) == String.split(@text)

    assert {%{structure_tree: []} = pdf, _result} = flow.(:artifact)
    assert Enum.count(pdf.operations, &(&1 == {:begin_artifact})) == 3

    assert {%{structure_tree: figures}, _result} = flow.(:figure)
    assert [%{tag: :figure, bbox: _}, %{tag: :figure}, %{tag: :figure}] = figures
  end

  test "a box without lines has no element" do
    for tag <- [:p, :h2, :artifact, :figure] do
      opts = [tag: true, tag_as: tag]
      {pdf, _result} = Box.flow_text(Tincture.new(), 50, 700, 60, 5, rich(@text), opts)
      assert {pdf.structure_tree, pdf.operations} == {[], []}

      boxes = [{50, 700, 60, 5}, {150, 700, 600, 400}]
      {pdf, _result} = Box.flow_across_boxes(Tincture.new(), rich("one two"), boxes, opts)
      assert length(pdf.structure_tree) == if(tag == :artifact, do: 0, else: 1)
    end
  end

  defp rich(text), do: RichText.from_plain(text, font: "Helvetica", size: 10)

  defp paragraphs(text),
    do:
      text
      |> String.split("\n", trim: true)
      |> Enum.map(&String.split/1)
      |> Enum.reject(&(&1 == []))

  # The words drawn in the marked content of an element, in its order.
  defp words(pdf, element) do
    for {page, mcid} <- Structure.content(element),
        {:text_at, _x, _y, word, _font} <-
          pdf
          |> PDF.page_operations(page)
          |> Enum.drop_while(&(not match?({:begin_marked_content, _tag, ^mcid}, &1)))
          |> Enum.take_while(&(&1 != {:end_marked_content})),
        do: word
  end

  defp assert_every_number_owned_once(pdf) do
    owned = pdf.structure_tree |> Structure.flatten() |> Enum.flat_map(&Structure.content/1)

    drawn =
      for page <- PDF.page_numbers(pdf),
          {:begin_marked_content, _tag, mcid} <- PDF.page_operations(pdf, page),
          do: {page, mcid}

    assert Enum.sort(owned) == Enum.sort(drawn)
  end
end
