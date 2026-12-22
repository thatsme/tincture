# Writes the documents scripts/glyph_check.py checks, one for each line of
# scripts/glyph_cases.tsv, each claiming PDF/A-2a and PDF/UA-1.
#
#   mix run scripts/glyph_documents.exs <out_dir>

[out] = System.argv()
File.mkdir_p!(out)

# An editable field in the font, its text about where a page's would be.
field = fn pdf, value ->
  Tincture.tag(pdf, :p, fn pdf ->
    Tincture.text_field(pdf, 28, 20, 580, 60, "text",
      font: "Test",
      size: 40,
      full_font: true,
      tooltip: "Text",
      value: value
    )
  end)
end

page = fn pdf, text ->
  Tincture.tag(pdf, :p, fn pdf ->
    pdf |> Tincture.set_font("Test", 40) |> Tincture.text_at(30, 45, text)
  end)
end

character = fn _, hex -> <<String.to_integer(hex, 16)::utf8>> end

for line <- File.stream!("scripts/glyph_cases.tsv"), not String.starts_with?(line, "#") do
  [name, font, subset, where, text] = line |> String.trim_trailing("\n") |> String.split("\t")
  text = Regex.replace(~r/\\u\{([0-9A-F]+)\}/, text, character)
  path = Path.join("test/fixtures/fonts", font)
  opts = [subset: String.to_atom(subset)]

  register =
    if Path.extname(font) == ".otf",
      do: &Tincture.register_otf_font/4,
      else: &Tincture.register_ttf_font/4

  pdf =
    Tincture.new()
    |> Tincture.page_size({640, 120})
    |> Tincture.set_metadata(title: name, author: "Tincture")
    |> Tincture.set_language("en")
    |> Tincture.set_pdf_a(:a2a)
    |> register.("Test", path, opts)
    |> then(fn pdf ->
      case where do
        "page" -> page.(pdf, text)
        "beside" -> pdf |> page.(text) |> field.("")
        "field" -> field.(pdf, text)
        "typed" -> field.(pdf, "a")
      end
    end)

  File.write!(Path.join(out, name <> ".pdf"), Tincture.export(pdf))
end
