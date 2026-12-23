# Hyphenates words in every language, for hyphen_check.py:
#
#     mix run scripts/hyphen_words.exs OUT_FILE
#
# Writes a line per word: the locale, the word, and the word with a hyphen at
# each break. The words are the everyday ones in scripts/hyphen_words.tsv, the
# exceptions of the pattern files, and one word made around each pattern, so
# that every pattern is used at least once.

alias Tincture.Typography.Hyphen

files = [
  en_gb: "hyph_en_GB.dic",
  da_dk: "hyph_da_DK.dic",
  fi_fi: "hyph_fi_FI.dic",
  nb_no: "hyph_nb_NO.dic",
  sv_se: "hyph_sv_SE.dic"
]

[out] = System.argv()

everyday =
  for line <-
        "scripts/hyphen_words.tsv" |> File.read!() |> String.split(["\r\n", "\n"], trim: true) do
    [locale, word] = String.split(line, "\t")
    {String.to_existing_atom(locale), word}
  end

# The letters of a pattern between those of its neighbours in the file. A dot
# in a pattern is the edge of a word, so nothing goes on that side of it.
made =
  for {locale, file} <- files do
    entries =
      "priv/hyphen/#{file}"
      |> File.read!()
      |> :unicode.characters_to_binary(:latin1)
      |> String.split("\n")
      |> Enum.drop(1)
      |> Enum.flat_map(&(&1 |> String.split("%") |> hd() |> String.split()))

    {patterns, others} = Enum.split_with(entries, &(&1 =~ ~r/[0-9]/))
    letters = Enum.map(patterns, &String.replace(&1, ~r/[0-9]/, ""))
    bare = Enum.map(letters, &String.replace(&1, ".", ""))
    [last | _] = Enum.reverse(bare)

    around =
      for {pattern, before, next} <- Enum.zip([letters, [last | bare], tl(bare) ++ [hd(bare)]]) do
        before = if String.starts_with?(pattern, "."), do: "", else: before <> last
        next = if String.ends_with?(pattern, "."), do: "", else: next <> last
        before <> String.replace(pattern, ".", "") <> next
      end

    exceptions = for word <- others, word =~ "-", do: String.replace(word, "-", "")
    # Shorter ones are left whole, whatever the patterns say.
    for word <- around ++ exceptions, String.length(word) > 4, do: {locale, word}
  end

lines =
  for {locale, word} <- Enum.uniq(everyday ++ List.flatten(made)) do
    [
      Atom.to_string(locale),
      "\t",
      word,
      "\t",
      word |> Hyphen.hyphenate(locale) |> Enum.join("-"),
      "\n"
    ]
  end

File.mkdir_p!(Path.dirname(out))
File.write!(out, lines)
IO.puts("#{length(lines)} words")
