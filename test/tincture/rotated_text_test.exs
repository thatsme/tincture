defmodule Tincture.RotatedTextTest do
  use ExUnit.Case, async: true

  alias Tincture.Font.Context
  alias Tincture.Layout.{Box, Template}
  alias Tincture.Typography.RichText
  alias Tincture.Typography.RichText.Run

  @serif "examples/fonts/LiberationSerif-Regular.ttf"
  @angles [30, 45, 90, 180, 270, -20, 12.5]
  @origin {220, 500}

  @text "Considerable arrangements notwithstanding, the hyphenation of paragraphs " <>
          "improves narrow columns, and every line keeps to its own baseline."

  # What each function draws, given an angle.
  defp drawings do
    rich =
      RichText.from_runs([
        %Run{text: @text <> " In ", font: "Helvetica", size: 11},
        %Run{text: "bold", font: "Helvetica-Bold", size: 14},
        %Run{text: ", and on it goes.", font: "Helvetica", size: 11}
      ])

    greek = RichText.from_plain("abc Ωμέγα def AVATAR Ωμέγα", font: "Helvetica", size: 12)
    serif = RichText.from_plain("AVATAR Tomorrow Two WAVE", font: "Serif", size: 12)

    paragraphs =
      for align <- [:left, :center, :right, :justified], mode <- [:greedy, :optimal] do
        {"paragraph #{align} #{mode}",
         &paragraph(&1, rich, [align: align, line_break: mode, hyphenate: :en_gb], &2)}
      end

    paragraphs ++
      [
        {"fallback fonts", &paragraph(&1, greek, [fallback_fonts: ["Serif"]], &2)},
        {"kerning", &paragraph(&1, serif, [kerning: :gpos], &2)},
        {"tagged hyphens",
         fn pdf, angle ->
           Tincture.tag(pdf, :p, [], &paragraph(&1, rich, [hyphenate: :en_gb], angle))
         end},
        {"box",
         fn pdf, angle ->
           {x, y} = @origin
           opts = [rotate: angle, align: :justified]
           pdf |> Box.flow_text(x, y, 130, 90, rich, opts) |> elem(0)
         end},
        {"box, tagged hyphens",
         fn pdf, angle ->
           {x, y} = @origin
           opts = [rotate: angle, hyphenate: :en_gb, tag: true]
           pdf |> Box.flow_text(x, y, 130, 90, rich, opts) |> elem(0)
         end},
        {"string with fallback fonts",
         fn pdf, angle ->
           {x, y} = @origin
           pdf = Tincture.set_font(pdf, "Helvetica", 12)
           Tincture.text_at_rotated_with_fallback(pdf, x, y, angle, "ab Ωμέγα cd Ω", ["Serif"])
         end},
        {"kerned string",
         fn pdf, angle ->
           {x, y} = @origin
           pdf = Tincture.set_font(pdf, "Serif", 12)
           Tincture.text_at_rotated_with_fallback(pdf, x, y, angle, "AVATAR", [], kerning: :gpos)
         end}
      ]
  end

  defp paragraph(pdf, rich, opts, angle) do
    {x, y} = @origin
    Tincture.text_paragraph(pdf, x, y, rich, 130, [{:rotate, angle} | opts])
  end

  defp new, do: Tincture.register_ttf_font(Tincture.new(), "Serif", @serif)

  defp pieces(pdf) do
    for {:text_at_rotated, x, y, angle, text, font} <- operations(pdf),
        do: {{x, y}, angle, text, font}
  end

  defp operations(pdf), do: Tincture.PDF.page_operations(pdf, 1)

  # Worked out here, and not with the function that the library uses.
  defp turn({x, y}, {origin_x, origin_y}, degrees) do
    radians = degrees * :math.pi() / 180
    distance = :math.sqrt((x - origin_x) ** 2 + (y - origin_y) ** 2)
    angle = :math.atan2(y - origin_y, x - origin_x) + radians
    {origin_x + distance * :math.cos(angle), origin_y + distance * :math.sin(angle)}
  end

  defp assert_turned(flat, turned, origin, angle, name) do
    assert length(flat) == length(turned), name

    for {{at, 0, text, font}, {drawn, drawn_angle, drawn_text, drawn_font}} <-
          Enum.zip(flat, turned) do
      assert {drawn_angle, drawn_text, drawn_font} == {angle, text, font}
      {x, y} = turn(at, origin, angle)
      {drawn_x, drawn_y} = drawn

      assert abs(drawn_x - x) < 1.0e-6 and abs(drawn_y - y) < 1.0e-6,
             "#{name} at #{angle}: #{inspect(text)} is at #{inspect(drawn)}, not #{inspect({x, y})}"
    end
  end

  test "each piece of rotated text is where turning the whole text puts it" do
    for {name, draw} <- drawings() do
      flat = pieces(draw.(new(), 0))
      assert length(flat) > 2, name

      for angle <- @angles,
          do: assert_turned(flat, pieces(draw.(new(), angle)), @origin, angle, name)
    end
  end

  test "the documents compared above have an added hyphen and a second font" do
    drawn = Map.new(drawings(), fn {name, draw} -> {name, pieces(draw.(new(), 30))} end)

    for name <- ["tagged hyphens", "box, tagged hyphens"],
        do: assert(Enum.any?(drawn[name], &match?({_, _, "-", _}, &1)), name)

    for name <- ["fallback fonts", "string with fallback fonts"] do
      fonts = for {_, _, _, {font, _}} <- drawn[name], uniq: true, do: font
      assert Enum.sort(fonts) == ["Helvetica", "Serif"], name
    end
  end

  test "a piece starts where the one before it ends, along the turned baseline" do
    pdf =
      new()
      |> Tincture.set_font("Helvetica", 12)
      |> Tincture.text_at_rotated_with_fallback(100, 100, 90, "abc Ωμέγα def", ["Serif"])

    [{first, _, text, {font, size}}, {second, _, _, _} | _] = pieces(pdf)
    width = Context.text_width(Context.from_pdf(pdf), font, size, text)

    assert first == {100, 100} or first == {100.0, 100.0}
    assert_in_delta elem(second, 0), 100, 1.0e-9
    assert_in_delta elem(second, 1), 100 + width, 1.0e-9
  end

  test "each box of several is turned about its own point" do
    rich = RichText.from_plain(@text, font: "Helvetica", size: 11)
    boxes = [{100, 700, 130, 30}, {300, 600, 130, 200}]

    draw = fn angle ->
      {pdf, %{box_results: results}} = Box.flow_across_boxes(new(), rich, boxes, rotate: angle)
      words = for l <- hd(results).lines, %RichText.Word{} = w <- l.tokens, do: w
      Enum.split(pieces(pdf), length(words))
    end

    {flat_first, flat_second} = draw.(0)
    {first, second} = draw.(40)
    assert flat_first != [] and flat_second != []
    assert_turned(flat_first, first, {100, 700}, 40, "first box")
    assert_turned(flat_second, second, {300, 600}, 40, "second box")
  end

  test "a template passes the angle on" do
    rich = RichText.from_plain(@text, font: "Helvetica", size: 11)

    [flat, turned] =
      for angle <- [0, 90] do
        {pdf, _result} =
          Template.render_document(new(), Template.new(columns: 1), rich, rotate: angle)

        pieces(pdf)
      end

    # The corner of the body on an A4 page: the first baseline is 0.8 of the size
    # below it.
    assert {{50.0, y}, 0, _word, _font} = hd(flat)
    assert_in_delta y, 762 - 0.8 * 11, 1.0e-9
    assert_turned(flat, turned, {50, 762}, 90, "template")
  end

  test "rotate: 0 puts every word where text without it is" do
    rich = RichText.from_plain(@text, font: "Helvetica", size: 11)
    {x, y} = @origin
    plain = Tincture.text_paragraph(new(), x, y, rich, 130, align: :justified)
    zero = Tincture.text_paragraph(new(), x, y, rich, 130, align: :justified, rotate: 0)

    words = for {:text_at, x, y, text, font} <- operations(plain), do: {{x, y}, 0, text, font}
    assert length(words) > 10
    assert pieces(zero) == words
  end
end
