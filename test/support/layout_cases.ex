defmodule Tincture.Test.LayoutCases do
  @moduledoc """
  Generated texts laid out in every way the library offers, and a fingerprint
  of each result.

  `test/fixtures/layout/0.5.2.txt` holds the fingerprints that version 0.5.2
  gives. They are read from the drawn operations and the returned results, with
  every number to its last bit.

  A case is chosen by `:erlang.phash2/2`, which gives the same number in every
  release of the VM, so the cases do not change with the Elixir version.
  """

  alias Tincture.Font.Context
  alias Tincture.Layout.{Box, Template}
  alias Tincture.Typography
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Run

  @words ~w(the layout of a document grows with-its text and every paragraph is broken into
            lines fit café naïve hyphen- typography AVATAR considerable
            supercalifragilisticexpialidociousness)
  @gaps [" ", " ", " ", " ", " ", " ", "  ", "\n", "\t", "\n\n", "", " \n "]
  @blank ["", " ", "\n\n", "\u00A0", " \u00A0\n\u00A0 ", "a\n\u00A0\nb"]
  @penalties [
    widow_penalty: 100,
    orphan_penalty: 50,
    hyphen_penalty: 70,
    consecutive_hyphen_penalty: 90,
    fitness_class_penalty: 30
  ]

  @count 240
  def count, do: @count

  def document do
    Tincture.new()
    |> Tincture.register_ttf_font("Serif", "examples/fonts/LiberationSerif-Regular.ttf")
    |> Tincture.register_ttf_font("Sans", "examples/fonts/LiberationSans-Regular.ttf")
  end

  @doc "Lays out case `i`: `{what it exercises, fingerprint}`."
  def run(pdf, i) do
    pick = picker(i)
    runs = runs(i, pick)
    width = pick.(:width, [40, 120, 230, 450])
    opts = options(pick)
    rich = RichText.from_runs(runs)

    paragraph =
      rich
      |> RichText.remeasure(Context.from_pdf(pdf))
      |> Typography.layout_paragraph(width, opts)

    second_width = pick.(:second_width, [width, 90])
    boxes = [{50, 700, width, pick.(:height, [5, 60, 200])}, {300, 700, second_width, 100}]
    # In a document that is tagged already, a box tags its text.
    page = if pick.(:tag, [true, false]), do: tagged(pdf), else: pdf
    {boxed, flow} = Box.flow_across_boxes(page, rich, boxes, opts)

    columns = pick.(:columns, [1, 2, 3])
    margins = pick.(:margins, [{50, 50, 50, 50}, {200, 150, 300, 300}])

    template =
      Template.new(page_size: :letter, columns: columns, margins: margins)
      |> Template.with_header("{page}")

    max_pages = pick.(:max_pages, [1, 3, 50])
    {paged, pages} = Template.render_document(pdf, template, rich, [max_pages: max_pages] ++ opts)

    drawing =
      [kerning: pick.(:kerning, [:off, :gpos]), bidi: pick.(:bidi, [:off, :basic])] ++
        rotation(pick)

    drawn = Tincture.text_paragraph(pdf, 50, 700, rich, width, drawing ++ opts)

    fingerprint =
      [
        rich.tokens,
        paragraph,
        boxed.pages,
        flow,
        paged.pages,
        pages,
        drawn.pages
      ]
      |> Enum.map_join(" ", &fingerprint/1)

    exercised =
      [
        opts[:align],
        opts[:line_break],
        {:columns, columns},
        length(runs) > 1 && :mixed_styles,
        String.trim(hd(runs).text) == "" && :blank,
        second_width != width && flow.boxes_used == 2 && :box_of_another_width,
        length(flow.box_results) == 2 && :two_boxes,
        flow.overflow? && :box_overflow,
        pages.pages_used > 3 && :many_pages,
        pages.overflow? && :document_overflow
      ]
      |> Enum.filter(& &1)

    {exercised, fingerprint}
  end

  @doc "The layout options of case `i`."
  def options_of(i), do: i |> picker() |> options()

  @doc "Whether the paragraph that case `i` draws by itself is rotated."
  def rotated?(i), do: rotation(picker(i)) != []

  @doc "The text of case `i`."
  def text_of(i), do: i |> runs(picker(i)) |> Enum.map_join(& &1.text)

  @doc "The words of case `i`, each as `{font, text}`: a word of two fonts is two."
  def words_of(i) do
    for %RichText.Word{} = word <- RichText.from_runs(runs(i, picker(i))).tokens,
        do: {word.font, word.text}
  end

  @doc "The font sizes in the text of case `i`."
  def sizes_of(i), do: i |> runs(picker(i)) |> Enum.map(& &1.size) |> Enum.uniq()

  defp rotation(pick), do: pick.(:rotate, [[], [rotate: 10]])

  defp picker(i),
    do: fn label, list -> Enum.at(list, :erlang.phash2({i, label}, length(list))) end

  defp tagged(pdf) do
    Tincture.tag(pdf, :p, [], fn pdf ->
      pdf |> Tincture.set_font("Helvetica", 11) |> Tincture.text_at(50, 750, "Tagged")
    end)
  end

  defp runs(i, pick) do
    runs =
      for r <- 1..pick.(:runs, [1, 1, 2, 3, 4]) do
        words = pick.({:length, r}, [1, 7, 30, 60, 90])

        text =
          Enum.map_join(1..words, &(pick.({:word, r, &1}, @words) <> pick.({:gap, r, &1}, @gaps)))

        %Run{
          text: text,
          font: pick.({:font, r}, ["Serif", "Sans", "Times-Roman", "Helvetica"]),
          size: pick.({:size, r}, [9, 11, 14.5]),
          style: pick.({:style, r}, [nil, :emphasis])
        }
      end

    case rem(i, 20) do
      0 -> [%Run{text: pick.(:blank, @blank), font: "Times-Roman", size: 11} | tl(runs)]
      1 -> [%Run{text: String.duplicate("unbroken", 100), font: "Serif", size: 11} | runs]
      _ -> runs
    end
  end

  defp options(pick) do
    [
      align: pick.(:align, [:left, :center, :right, :justified, :justified]),
      line_break: pick.(:line_break, [:greedy, :optimal]),
      justify_min_space_multiplier: pick.(:shrink, [1.0, 0.7]),
      optimal_cost_model: pick.(:cost, [:box_glue, :quadratic])
    ] ++
      pick.(:stretch, [
        [],
        [justify_max_space_multiplier: 1.5],
        [justify_max_space_multiplier: 3.0]
      ]) ++ pick.(:more, [[], [line_height: 15], @penalties])
  end

  defp fingerprint(term) do
    :md5 |> :crypto.hash(bytes(term)) |> Base.encode16(case: :lower) |> binary_part(0, 12)
  end

  # The term written out by hand: neither `inspect/2` nor the external term
  # format is the same in every version. A map's keys are sorted.
  defp bytes(term) when is_float(term), do: <<?f, term::float-64>>
  defp bytes(term) when is_integer(term), do: ["i", Integer.to_string(term), ";"]
  defp bytes(term) when is_atom(term), do: ["a", Atom.to_string(term), ";"]
  defp bytes(term) when is_binary(term), do: ["b", Integer.to_string(byte_size(term)), ":", term]
  defp bytes(term) when is_list(term), do: ["[", Enum.map(term, &bytes/1), "]"]

  defp bytes(term) when is_tuple(term),
    do: ["{", term |> Tuple.to_list() |> Enum.map(&bytes/1), "}"]

  # Words have had a `part` since 0.5.6, which is nil in all that is recorded.
  defp bytes(%{part: nil} = term), do: term |> Map.delete(:part) |> bytes()

  defp bytes(term) when is_map(term), do: ["%", term |> Map.to_list() |> Enum.sort() |> bytes()]
end
