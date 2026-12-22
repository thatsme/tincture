defmodule Tincture.Font.CFF.CIDKeyedTest do
  @moduledoc """
  The rebuilt CFF of an OpenType font (docs/design/0.5.1-glyph-mapping.md).
  That a page drawn with one is right is checked by scripts/glyph_check.py;
  these tests are for what no real font at hand has.
  """
  use ExUnit.Case, async: true

  alias Tincture.Font.CFF
  alias Tincture.Font.CFF.Charstring
  alias Tincture.Font.CFF.CIDKeyed

  @no_subrs %{global: {}, local: {}}

  defp int(value), do: <<28, value::16-signed>>
  defp ints(values), do: Enum.map_join(values, &int/1)

  defp index([]), do: <<0::16>>

  defp index(objects) do
    offsets = Enum.scan([1 | objects], fn object, at -> at + byte_size(object) end)

    <<length(objects)::16, 4>> <>
      for(o <- offsets, into: <<>>, do: <<o::32>>) <> Enum.join(objects)
  end

  # A name-keyed CFF table; `top` holds further Top DICT entries.
  defp cff(charstrings, top \\ <<>>) do
    charstrings = index(charstrings)

    build = fn at ->
      <<1, 0, 4, 4>> <>
        index(["Probe"]) <>
        index([top <> <<29, at::32, 17>>]) <> index([]) <> index([])
    end

    build.(byte_size(build.(0))) <> charstrings
  end

  # What a reader finds in a rebuilt table: {[{cid, charstring}], Font DICT}.
  defp read(cff) do
    at = fn offset ->
      {:ok, index} = CFF.parse_index(binary_part(cff, offset, byte_size(cff) - offset))
      index
    end

    names = at.(4)
    %{objects: [top]} = at.(4 + names.size)
    top = dict(top)

    [charset_at] = top[15]
    [charstrings_at] = top[17]
    [array_at] = top[{12, 36}]
    charstrings = at.(charstrings_at).objects
    <<_::binary-size(charset_at), 2, ranges::binary>> = cff

    {Enum.zip([0 | cids(ranges, length(charstrings) - 1)], charstrings),
     dict(hd(at.(array_at).objects))}
  end

  defp cids(_ranges, 0), do: []

  defp cids(<<first::16, left::16, rest::binary>>, count),
    do: Enum.to_list(first..(first + left)) ++ cids(rest, count - left - 1)

  defp dict(data, operands \\ [], entries \\ %{})
  defp dict(<<>>, [], entries), do: entries

  defp dict(<<12, op, rest::binary>>, operands, entries),
    do: dict(rest, [], Map.put(entries, {12, op}, Enum.reverse(operands)))

  defp dict(<<op, rest::binary>>, operands, entries) when op <= 21,
    do: dict(rest, [], Map.put(entries, op, Enum.reverse(operands)))

  defp dict(data, operands, entries) do
    {:ok, number, rest} = CFF.parse_dict_number(data)
    dict(rest, [number | operands], entries)
  end

  describe "build/4" do
    @glyphs [<<14>>, <<139, 22, 14>>, <<140, 22, 14>>, <<141, 22, 14>>]

    test "gives each code its glyph, in code order, two codes to one glyph included" do
      {:ok, cff, false} =
        CIDKeyed.build(cff(@glyphs), 1000, %{0xD800 => 3, 65 => 1, 66 => 3}, :drop)

      [notdef, a, _b, c] = @glyphs
      assert {[{0, ^notdef}, {65, ^a}, {66, ^c}, {0xD800, ^c}], _} = read(cff)
    end

    test "an empty glyph draws nothing and has no width" do
      {:ok, cff, _} = CIDKeyed.build(cff(@glyphs), 1000, %{65 => :empty}, :drop)
      assert {[_, {65, <<28, 0, 0, 14>>}], _} = read(cff)
      assert Charstring.empty(600) == int(-600) <> <<14>>
    end

    test "keeps the glyphs no code draws at CIDs that are no code" do
      {:ok, cff, true} = CIDKeyed.build(cff(@glyphs), 1000, %{1 => 3}, :keep)
      [notdef, a, b, c] = @glyphs
      assert {[{0, ^notdef}, {1, ^c}, {2, ^a}, {3, ^b}], _} = read(cff)
    end

    test "past 65,535 glyphs, drops the ones no code draws, or refuses" do
      font = cff(List.duplicate(<<14>>, 65_535))
      fits = Map.new(1..100, &{&1, &1})

      assert {:ok, _, true} = CIDKeyed.build(font, 1000, fits, :require)

      # One glyph under two codes is one entry too many.
      twice = Map.put(fits, 101, 100)
      assert {:ok, cff, false} = CIDKeyed.build(font, 1000, twice, :keep)
      assert {entries, _} = read(cff)
      assert length(entries) == 102
      assert CIDKeyed.build(font, 1000, twice, :require) == {:error, {:too_many_glyphs, 65_536}}
    end

    test "writes a scale the font leaves to head, in the Font DICT" do
      {:ok, cff, _} = CIDKeyed.build(cff(@glyphs), 2048, %{65 => 1}, :drop)
      {_, font_dict} = read(cff)
      assert font_dict[{12, 7}] == [1 / 2048, 0, 0, 1 / 2048, 0, 0]

      {:ok, cff, _} = CIDKeyed.build(cff(@glyphs), 1000, %{65 => 1}, :drop)
      {_, font_dict} = read(cff)
      refute Map.has_key?(font_dict, {12, 7})
    end

    test "refuses a scale that contradicts head" do
      # .001 0 0 .001 0 0 FontMatrix
      matrix = <<30, 0xA0, 0x01, 0xFF, 139, 139, 30, 0xA0, 0x01, 0xFF, 139, 139, 12, 7>>
      assert {:ok, _, _} = CIDKeyed.build(cff(@glyphs, matrix), 1000, %{65 => 1}, :drop)

      assert CIDKeyed.build(cff(@glyphs, matrix), 2048, %{65 => 1}, :drop) == {:error, :scale}
    end

    test "refuses what it cannot read, and a glyph the font does not have" do
      assert CIDKeyed.build(<<1, 0, 4>>, 1000, %{65 => 1}, :drop) == {:error, :malformed}
      assert CIDKeyed.build(cff(@glyphs), 1000, %{65 => 4}, :drop) == {:error, :malformed}

      truncated = binary_part(cff(@glyphs), 0, byte_size(cff(@glyphs)) - 1)
      assert CIDKeyed.build(truncated, 1000, %{65 => 1}, :drop) == {:error, :malformed}
    end

    test "names the glyph whose parts are missing" do
      composite = ints([10, 20, 101, 194]) <> <<14>>
      font = cff([<<14>>, composite])
      assert CIDKeyed.build(font, 1000, %{65 => 1}, :drop) == {:error, {:composite, 1}}
    end
  end

  describe "Charstring.expand/3" do
    @accent <<28, 7::16, 28, 9::16, 21, 28, 11::16, 6, 14>>

    # "e" is SID 70 and "acute" SID 125.
    defp expand(base, accent \\ @accent) do
      composite = ints([500, 100, 300, 101, 194]) <> <<14>>
      Charstring.expand(composite, @no_subrs, &%{70 => base, 125 => accent}[&1])
    end

    test "places the accent from the origin, wherever the base's outline ends" do
      flex1 = <<12, 37>>
      hflex = <<12, 34>>
      hflex1 = <<12, 36>>
      flex = <<12, 35>>

      # {operator, arguments, where the pen ends from (1, 2)}
      for {operator, arguments, {x, y}} <- [
            {<<5>>, [3, 4, 5, 6], {8, 10}},
            {<<6>>, [3, 4, 5], {8, 4}},
            {<<7>>, [3, 4, 5], {4, 8}},
            {<<8>>, [1, 2, 3, 4, 5, 6], {9, 12}},
            {<<26>>, [9, 1, 2, 3, 4], {11, 8}},
            {<<27>>, [9, 1, 2, 3, 4], {7, 12}},
            {<<30>>, [1, 2, 3, 4, 5], {6, 9}},
            {<<31>>, [1, 2, 3, 4, 5], {8, 7}},
            {hflex, [1, 2, 3, 4, 5, 6, 7], {25, 0}},
            {hflex1, [1, 2, 3, 4, 5, 6, 7, 8, 9], {31, 0}},
            {flex, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 50], {36, 42}},
            {flex1, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11], {0, 41}}
          ] do
        base = ints([1, 2]) <> <<21>> <> ints(arguments) <> operator <> <<14>>
        {:ok, charstring} = expand(base)

        outline = ints([500, 1, 2]) <> <<21>> <> ints(arguments) <> operator
        accent = ints([107 - 1 - x, 309 - 2 - y]) <> <<21>> <> int(11) <> <<6, 14>>
        assert charstring == outline <> accent, "operator #{inspect(operator)}"
      end
    end

    test "leaves out the hints, and the widths, of both parts" do
      # 40 1 2 hstemhm 3 4 hintmask <mask> 5 hmoveto 6 hlineto endchar
      base = ints([40, 1, 2]) <> <<18>> <> ints([3, 4]) <> <<19, 0xC0>> <> int(5) <> <<22>>
      {:ok, charstring} = expand(base <> int(6) <> <<6, 14>>)

      assert charstring ==
               ints([500, 5]) <>
                 <<22>> <>
                 int(6) <> <<6>> <> ints([107 - 11, 309]) <> <<21>> <> int(11) <> <<6, 14>>
    end

    test "finds an endchar in a subroutine, and a computed argument" do
      # Subroutine numbers are biased by 107. 50 2 mul = 100.
      global = <<14>>
      composite = ints([500, 50, 2]) <> <<12, 24>> <> ints([300, 101, 194, -107]) <> <<29>>
      part = &%{70 => <<14>>, 125 => @accent}[&1]

      assert {:ok, charstring} =
               Charstring.expand(composite, %{global: {global}, local: {}}, part)

      assert charstring == ints([500, 107, 309]) <> <<21>> <> int(11) <> <<6, 14>>
    end

    test "computes with a copy of an earlier operand, and refuses one that is not there" do
      expected = ints([500, 107, 309]) <> <<21>> <> int(11) <> <<6, 14>>
      index_mul = <<12, 29, 12, 24>>
      part = &%{70 => <<14>>, 125 => @accent}[&1]

      # Each leaves 500 100. An index below zero copies the top operand.
      for start <- [
            ints([500, 10, 0]) <> index_mul,
            ints([500, 10, -3]) <> index_mul,
            ints([500, 4, 25, 1]) <> index_mul <> <<12, 28, 12, 18>>
          ] do
        composite = start <> ints([300, 101, 194]) <> <<14>>
        assert Charstring.expand(composite, @no_subrs, part) == {:ok, expected}
      end

      beyond = ints([500, 10, 2]) <> index_mul <> ints([300, 101, 194]) <> <<14>>
      refute match?({:ok, _}, Charstring.expand(beyond, @no_subrs, part))
      refute match?({:ok, _}, Charstring.expand(int(0) <> index_mul, @no_subrs, part))
    end

    test "returns any other charstring as it is" do
      for charstring <- [<<14>>, @accent, <<139, 22>>] do
        assert Charstring.expand(charstring, @no_subrs, fn _ -> nil end) == {:ok, charstring}
      end
    end

    test "refuses a missing or nested part, and what cannot be followed" do
      assert expand(nil) == {:error, :composite}
      assert expand(ints([1, 2, 101, 194]) <> <<14>>) == {:error, :composite}

      # A reserved operator, a subroutine that is not there, a short stack.
      for bytes <- [<<2, 14>>, <<139, 10>>, <<139, 12, 10>>, <<139, 12, 12, 14>>] do
        assert Charstring.expand(bytes, @no_subrs, fn _ -> nil end) == {:error, :malformed}
      end
    end
  end

  test "a DICT's real numbers may leave out the digits before or after the point" do
    for {bytes, value} <- [
          {<<0xA0, 0x37, 0x5F>>, 0.0375},
          {<<0xEA, 0x5F>>, -0.5},
          {<<0x5A, 0xFF>>, 5.0},
          {<<0x1C, 0x3F>>, 0.001},
          {<<0xA5, 0xB2, 0xFF>>, 50.0}
        ] do
      assert {:ok, ^value, ""} = CFF.parse_dict_number(<<30, bytes::binary>>)
    end

    assert CFF.parse_dict_number(<<30, 0xAF>>) == :error
    assert CFF.parse_dict_number(<<30, 0xFF>>) == :error
  end
end
