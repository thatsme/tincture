defmodule Tincture.Layout.LayoutGrowthTest do
  # Twice the text may take about twice the work and twice the memory. The
  # work is counted in reductions and the memory in words allocated, which do
  # not depend on the machine or its load as time does. Both are needed: the VM
  # counts almost no reductions for copying a list, which is what appending to
  # one does, but the copy is allocated.
  use ExUnit.Case, async: true

  alias Tincture.Font.Context
  alias Tincture.Layout.{Box, Table, Template}
  alias Tincture.Test.LargeFont
  alias Tincture.Typography
  alias Tincture.Typography.{LineBreak, RichText}
  alias Tincture.Typography.RichText.Run

  @words 4_000
  # Twice for twice the text; four times when all of it is gone over for each
  # part of it. The rows of a table count as text. The CJK cases have twice the
  # characters in a font of twice the glyphs: four times when a glyph is found
  # by walking the list of them.
  @limit 3.0

  @cases [
    :from_plain,
    :from_runs,
    :from_tokens,
    :greedy,
    :one_wide_line,
    :optimal,
    :hyphenated_greedy,
    :hyphenated_optimal,
    :break_text,
    :text_paragraph,
    :flow_text,
    :flow_across_boxes,
    :document_one_page,
    :document_every_page,
    :hyphenated_document,
    :pages_one_by_one,
    :table,
    :tagged_table,
    :cjk_measured,
    :cjk_page,
    :cjk_export
  ]

  for name <- @cases do
    test "#{name}: twice the text is not much more than twice the cost" do
      once = cost(unquote(name), @words)
      twice = cost(unquote(name), 2 * @words)

      for measure <- [:reductions, :words] do
        ratio = Float.round(twice[measure] / once[measure], 2)
        assert ratio < @limit, "twice the text took #{ratio} times the #{measure}"
      end
    end
  end

  # Runs in a process of its own, so that nothing else is counted, and with a
  # tracer that adds up what its garbage collections free.
  defp cost(name, words) do
    input = input(name, words)
    tracer = spawn_link(fn -> count_freed(0) end)

    Task.async(fn ->
      :erlang.garbage_collect()
      :erlang.trace(self(), true, [:garbage_collection, {:tracer, tracer}])
      {:reductions, before} = Process.info(self(), :reductions)
      lay_out(name, input)
      {:reductions, now} = Process.info(self(), :reductions)
      # Nothing holds the result any more, so this frees all that is left.
      :erlang.garbage_collect()
      :erlang.trace(self(), false, [:garbage_collection])
      delivered = :erlang.trace_delivered(self())
      receive do: ({:trace_delivered, _pid, ^delivered} -> :ok)
      send(tracer, {:freed, self()})
      freed = receive do: ({:freed, freed} -> freed)

      %{reductions: now - before, words: freed}
    end)
    |> Task.await(20_000)
  end

  defp count_freed(freed) do
    receive do
      {:trace, _pid, event, info} when event in [:gc_minor_start, :gc_major_start] ->
        count_freed(freed + live(info))

      {:trace, _pid, event, info} when event in [:gc_minor_end, :gc_major_end] ->
        count_freed(freed - live(info))

      {:freed, to} ->
        send(to, {:freed, freed})
    end
  end

  defp live(info), do: info[:heap_size] + info[:old_heap_size] + info[:mbuf_size]

  defp text(words) do
    vocabulary = ~w(the layout of a document grows with its text information considerable)
    Enum.map_join(1..words, " ", &Enum.at(vocabulary, :erlang.phash2(&1, 11)))
  end

  defp input(name, words) when name in [:from_plain, :break_text], do: text(words)

  defp input(:from_runs, words) do
    for i <- 1..words, do: %Run{text: "word ", font: "Helvetica", size: 9 + rem(i, 2)}
  end

  defp input(:from_tokens, words), do: RichText.from_runs(input(:from_runs, words)).tokens
  defp input(:pages_one_by_one, words), do: List.duplicate(rich(400), div(words, 400))

  # One row for eight words: 500 rows, then 1,000.
  defp input(name, words) when name in [:table, :tagged_table] do
    for i <- 1..div(words, 8), do: ["Item #{i}", "The description of an item", "2", "#{i}.00"]
  end

  defp input(:cjk_export, words) do
    pdf = LargeFont.register(Tincture.new(), "CJK", words)
    pdf |> Tincture.set_font("CJK", 11) |> Tincture.text_at(50, 700, LargeFont.text(words))
  end

  defp input(name, words) when name in [:cjk_measured, :cjk_page],
    do: {LargeFont.register(Tincture.new(), "CJK", words), LargeFont.text(words)}

  defp input(_name, words), do: rich(words)

  defp rich(words), do: RichText.from_plain(text(words), font: "Times-Roman", size: 11)

  defp lay_out(:from_plain, text), do: RichText.from_plain(text, font: "Times-Roman", size: 11)
  defp lay_out(:from_runs, runs), do: RichText.from_runs(runs)
  defp lay_out(:from_tokens, tokens), do: RichText.from_tokens(tokens)
  defp lay_out(:greedy, rich), do: Typography.layout_paragraph(rich, 450)

  defp lay_out(:one_wide_line, rich),
    do: Typography.layout_paragraph(rich, 1.0e9, align: :justified)

  defp lay_out(:optimal, rich),
    do: Typography.layout_paragraph(rich, 450, align: :justified, line_break: :optimal)

  defp lay_out(:hyphenated_greedy, rich),
    do: Typography.layout_paragraph(rich, 150, hyphenate: :en_gb)

  defp lay_out(:hyphenated_optimal, rich),
    do: Typography.layout_paragraph(rich, 150, hyphenate: :en_gb, line_break: :optimal)

  defp lay_out(:hyphenated_document, rich) do
    template = Template.new(columns: 3)
    Template.render_document(Tincture.new(), template, rich, hyphenate: :en_gb, max_pages: 500)
  end

  defp lay_out(:break_text, text), do: LineBreak.break_text(text, "Times-Roman", 11, 200)

  defp lay_out(:text_paragraph, rich),
    do: Tincture.text_paragraph(Tincture.new(), 50, 700, rich, 450)

  defp lay_out(:flow_text, rich), do: Box.flow_text(Tincture.new(), 50, 700, 450, 650, rich)

  defp lay_out(:flow_across_boxes, rich) do
    boxes = for i <- 1..200, do: {50, 700, 100 + rem(i, 2) * 100, 100}
    Box.flow_across_boxes(Tincture.new(), rich, boxes)
  end

  defp lay_out(:document_one_page, rich),
    do: Template.render_document(Tincture.new(), Template.new(), rich, max_pages: 1)

  defp lay_out(:document_every_page, rich),
    do: Template.render_document(Tincture.new(), Template.new(columns: 2), rich)

  defp lay_out(:pages_one_by_one, pages) do
    Enum.reduce(pages, Tincture.new(), fn rich, pdf ->
      {pdf, _result} = Template.render(pdf, Template.new(), rich)
      Tincture.add_page(pdf)
    end)
  end

  defp lay_out(:table, rows), do: Table.render(Tincture.new(), 50, 800, :auto, rows)

  defp lay_out(:tagged_table, rows),
    do: Table.render(Tincture.new(), 50, 800, :auto, rows, header_rows: 1, tag: true)

  defp lay_out(:cjk_measured, {pdf, text}),
    do: pdf |> Context.from_pdf() |> Context.text_width("CJK", 11, text)

  defp lay_out(:cjk_page, {pdf, text}) do
    rich = RichText.from_plain(text, font: "CJK", size: 11, context: Context.from_pdf(pdf))
    Tincture.text_paragraph(pdf, 50, 700, rich, 450)
  end

  defp lay_out(:cjk_export, pdf), do: Tincture.export(pdf)
end
