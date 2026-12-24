# Writes a document for scripts/rotated_text_check.py: one square page for each
# of 0, 90, 180 and 270 degrees, with the same text turned about the middle of
# the page. Turned back, every page should look like the first.
#
#   mix run scripts/rotated_text.exs <out.pdf>

alias Tincture.Layout.Box
alias Tincture.Typography.RichText
alias Tincture.Typography.RichText.Run

[out] = System.argv()
File.mkdir_p!(Path.dirname(out))

rich =
  RichText.from_runs([
    %Run{text: "A considerable paragraph in ", font: "Serif", size: 12},
    %Run{text: "two sizes", font: "Serif", size: 16},
    %Run{text: ", hyphenated and justified, turned as a whole.", font: "Serif", size: 12}
  ])

greek = RichText.from_plain("Fallback Ωμέγα and back", font: "Helvetica", size: 12)
options = [align: :justified, hyphenate: :en_gb, line_height: 18]

draw = fn pdf, angle ->
  {pdf, _result} = Box.flow_text(pdf, 200, 200, 150, 60, rich, [{:rotate, angle} | options])

  # The second and third text begin elsewhere on the page, at the same place
  # once the page is turned back.
  [{left_x, left_y}, {up_x, up_y}] =
    for {dx, dy} <- [{-180, 100}, {-180, -60}] do
      case angle do
        0 -> {200 + dx, 200 + dy}
        90 -> {200 - dy, 200 + dx}
        180 -> {200 - dx, 200 - dy}
        270 -> {200 + dy, 200 - dx}
      end
    end

  pdf
  |> Tincture.text_paragraph(left_x, left_y, rich, 160, [{:rotate, angle} | options])
  |> Tincture.text_paragraph(up_x, up_y, greek, 90, rotate: angle, fallback_fonts: ["Serif"])
end

pdf =
  Tincture.new()
  |> Tincture.page_size({400, 400})
  |> Tincture.register_ttf_font("Serif", "examples/fonts/LiberationSerif-Regular.ttf")

[90, 180, 270]
|> Enum.reduce(draw.(pdf, 0), fn angle, pdf -> pdf |> Tincture.add_page() |> draw.(angle) end)
|> Tincture.save(out)
|> then(fn :ok -> IO.puts("wrote #{out}") end)
