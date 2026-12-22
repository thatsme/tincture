# Uses the library the way an application does, and prints what came out.
#
# scripts/check_package.exs runs this twice, on the repository and on the
# unpacked Hex package, and the two outputs have to match. It reads every kind
# of file the package ships in priv/, because a missing one is not always an
# error: a standard font that is not there is an unknown font, and a
# hyphenation file without its patterns breaks no words.
#
# The one argument is the directory holding the example fonts, which the
# package does not ship.

alias Tincture.Typography.Hyphen

[fonts] = System.argv()

show = fn label, value ->
  IO.puts("probe #{label}: #{inspect(value, limit: :infinity, printable_limit: :infinity)}")
end

digest = fn binary -> :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower) end

show.("version", to_string(Application.spec(:tincture, :vsn)))

for font <- [
      "Courier",
      "Courier-Bold",
      "Courier-BoldOblique",
      "Courier-Oblique",
      "Helvetica",
      "Helvetica-Bold",
      "Helvetica-BoldOblique",
      "Helvetica-Oblique",
      "Symbol",
      "Times-Bold",
      "Times-BoldItalic",
      "Times-Italic",
      "Times-Roman",
      "ZapfDingbats"
    ] do
  true = Tincture.Font.standard_font?(font)
  show.(font, Tincture.Font.text_width(font, 12, "Tincture 0123"))
end

for {word, locale, parts} <- [
      {"manuscript", :en_gb, ["ma", "nu", "script"]},
      {"diagno", :da_dk, ["di", "ag", "no"]},
      {"asiakas", :fi_fi, ["asia", "kas"]},
      {"albuen", :nb_no, ["al", "bu", "en"]},
      {"cyklop", :sv_se, ["cy", "klop"]}
    ] do
  ^parts = Hyphen.hyphenate(word, locale)
  show.(locale, parts)
end

plain =
  Tincture.new()
  |> Tincture.set_font("Helvetica", 12)
  |> Tincture.text_at(72, 720, "Set in a standard font")
  |> Tincture.text_field(72, 640, 200, 20, "name")

show.("plain", digest.(Tincture.export(plain)))

archival =
  Tincture.new()
  |> Tincture.set_metadata(title: "Package probe")
  |> Tincture.set_language("en-GB")
  |> Tincture.set_pdf_a(:a2a)
  |> Tincture.register_ttf_font("Body", Path.join(fonts, "LiberationSans-Regular.ttf"))
  |> Tincture.set_font("Body", 12)
  |> Tincture.tag(:p, &Tincture.text_at(&1, 72, 720, "Set in an embedded font"))

show.("archival", digest.(Tincture.export(archival)))

encrypted = Tincture.encrypt(plain, user_password: "secret")
true = Tincture.export(encrypted) =~ "/Encrypt"

path = Path.join(System.tmp_dir!(), "tincture-probe-#{System.unique_integer([:positive])}.pdf")
Tincture.save(plain, path)
true = File.read!(path) == Tincture.export(plain)
File.rm!(path)

IO.puts("probe finished")
