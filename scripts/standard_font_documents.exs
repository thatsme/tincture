# Writes the documents scripts/standard_font_check.py checks: one for each of
# the standard 14 fonts, with every character Tincture draws in it.
#
#   mix run scripts/standard_font_documents.exs <out_dir>
#
# Each character is a word of a paragraph, so that where it stands depends on
# the measured width of every character before it. The words are written to
# words.tsv: font, line, word.

[out] = System.argv()
File.mkdir_p!(out)

rows =
  for line <- File.stream!("test/fixtures/standard_fonts/adobe.tsv"),
      not String.starts_with?(line, "#") do
    [set, hex | _] = String.split(line, "\t")
    {set, <<String.to_integer(hex, 16)::utf8>>}
  end

# A space, a no-break space and a soft hyphen are no words by themselves.
characters = fn set ->
  for {^set, character} <- rows, character not in [" ", "\u00A0", "\u00AD"], do: character
end

written =
  for font <- Tincture.Font.Standard.names() do
    lines =
      if font in ["Symbol", "ZapfDingbats"],
        do: Enum.chunk_every(characters.(font), 18),
        else: Enum.chunk_every(characters.("Latin"), 18) ++ [["a\u00A0b", "hi\u00ADhi", "€", "9"]]

    pdf =
      lines
      |> Enum.with_index()
      |> Enum.reduce(Tincture.page_size(Tincture.new(), {620, 440}), fn {words, i}, pdf ->
        rich =
          Tincture.Typography.RichText.from_plain(Enum.join(words, " "), font: font, size: 20)

        Tincture.text_paragraph(pdf, 20, 400 - 30 * i, rich, 10_000)
      end)

    File.write!(Path.join(out, font <> ".pdf"), Tincture.export(pdf))

    for {words, i} <- Enum.with_index(lines), word <- words, do: "#{font}\t#{i}\t#{word}\n"
  end

File.write!(Path.join(out, "words.tsv"), written)
