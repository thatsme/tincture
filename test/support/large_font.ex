defmodule Tincture.Test.LargeFont do
  @moduledoc """
  A valid TrueType font with as many glyphs as asked for, as a CJK font has.

  Glyph 1 is the space. Glyph `n + 2` is the character `U+4E00 + n`, so a later
  character has a higher glyph ID. That is what a lookup which walks a list
  takes longer for. Neighbouring glyphs have different widths.
  """

  @units_per_em 1000
  @first 0x4E00

  @doc "The first `count` characters of the font, in phrases of eight."
  @spec text(pos_integer()) :: String.t()
  def text(count) do
    @first..(@first + count - 1)
    |> Enum.chunk_every(8)
    |> Enum.map_join(" ", &List.to_string/1)
  end

  @doc "The advance width of a glyph, in font design units."
  @spec advance_units(non_neg_integer()) :: pos_integer()
  def advance_units(glyph_id), do: 900 + rem(glyph_id, 97)

  @doc "Registers a font with `count` characters and a space as `name`."
  @spec register(Tincture.PDF.t(), String.t(), pos_integer()) :: Tincture.PDF.t()
  def register(pdf, name, count) do
    path =
      Path.join(System.tmp_dir!(), "tincture_large_#{System.unique_integer([:positive])}.ttf")

    File.write!(path, binary(count))

    try do
      Tincture.register_ttf_font(pdf, name, path)
    after
      File.rm(path)
    end
  end

  @doc "The font as a binary."
  @spec binary(pos_integer()) :: binary()
  def binary(count) do
    glyphs = count + 2
    # A glyph with a bounding box and no contours, padded to 12 bytes.
    outline = <<0::16, 0::16, 0::16, 900::16, 800::16, 0::16>>

    build([
      # The last two fields: loca holds 32-bit offsets, glyphDataFormat 0.
      {"head", <<0::size(18)-unit(8), @units_per_em::16, 0::size(30)-unit(8), 1::16, 0::16>>},
      {"hhea", <<0::size(34)-unit(8), glyphs::16>>},
      {"maxp", <<0x0001_0000::32, glyphs::16>>},
      {"hmtx", for(id <- 0..(glyphs - 1), into: <<>>, do: <<advance_units(id)::16, 0::16>>)},
      {"cmap", cmap(count)},
      {"loca", for(id <- 0..glyphs, into: <<>>, do: <<id * byte_size(outline)::32>>)},
      {"glyf", :binary.copy(outline, glyphs)}
    ])
  end

  # Format 12: the space, then all the other characters as one group.
  defp cmap(count) do
    groups = <<?\s::32, ?\s::32, 1::32, @first::32, @first + count - 1::32, 2::32>>
    subtable = <<12::16, 0::16, 16 + byte_size(groups)::32, 0::32, 2::32, groups::binary>>
    <<0::16, 1::16, 3::16, 10::16, 12::32, subtable::binary>>
  end

  defp build(tables) do
    header = <<0x0001_0000::32, length(tables)::16, 0::16, 0::16, 0::16>>

    {records, _end} =
      Enum.map_reduce(tables, byte_size(header) + 16 * length(tables), fn {tag, data}, offset ->
        {<<tag::binary-size(4), 0::32, offset::32, byte_size(data)::32>>,
         offset + byte_size(data)}
      end)

    IO.iodata_to_binary([header, records, Enum.map(tables, &elem(&1, 1))])
  end
end
