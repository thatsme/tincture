defmodule Tincture.Font.CFF.CIDKeyed do
  @moduledoc false

  # Rebuilds an OpenType font's CFF table as a CID-keyed CFF whose CIDs are the
  # codes a document writes, so that /Identity-H draws the right glyphs. The
  # charset does what /CIDToGIDMap does for a TrueType font. The reasons, and
  # what was measured, are in docs/design/0.5.1-glyph-mapping.md.
  #
  # Every offset is written afresh; nothing is patched in place. A font this
  # module cannot rebuild exactly is an error, never an approximation.

  alias Tincture.Font.CFF
  alias Tincture.Font.CFF.Charstring

  @max_glyphs 65_535

  @charstrings 17
  @private 18
  @subrs 19
  @nominal_width 21
  @charset 15
  @font_bbox 5
  @paint_type {12, 5}
  @charstring_type {12, 6}
  @font_matrix {12, 7}
  @stroke_width {12, 8}
  @ros {12, 30}
  @cid_count {12, 34}
  @fd_array {12, 36}
  @fd_select {12, 37}

  # The first string of a String INDEX: 0 to 390 are the standard strings.
  @first_custom_sid 391

  @typedoc "What a code draws: a glyph of the font, or nothing, at no width."
  @type glyph :: non_neg_integer() | :empty

  @type reason ::
          :malformed
          | :scale
          | {:composite, non_neg_integer()}
          | {:too_many_glyphs, pos_integer()}

  @doc """
  The CFF table with one glyph entry per code.

  `entries` maps a code to the glyph it draws. `rest` says what happens to the
  glyphs no code draws: `:drop` leaves them out, `:keep` keeps them if all of
  them fit, and `:require` is an error if they do not. The result says whether
  every glyph of the font was kept.
  """
  @spec build(binary(), pos_integer(), %{pos_integer() => glyph()}, :drop | :keep | :require) ::
          {:ok, binary(), whole? :: boolean()} | {:error, reason()}
  def build(cff, units_per_em, entries, rest) do
    with {:ok, font} <- read(cff),
         {:ok, font} <- with_scale(font, units_per_em),
         {:ok, glyphs, whole?} <- arrange(entries, tuple_size(font.charstrings), rest),
         :ok <- check_scale(font, units_per_em, glyphs),
         {:ok, charstrings} <- charstrings(font, glyphs) do
      {:ok, write(font, glyphs, charstrings), whole?}
    end
  end

  # Reading

  defp read(<<_major, _minor, header_size, _off_size, _::binary>> = cff) do
    with {:ok, names} <- index_at(cff, header_size),
         {:ok, tops} <- index_at(cff, header_size + names.size),
         strings_at = header_size + names.size + tops.size,
         {:ok, strings} <- index_at(cff, strings_at),
         globals_at = strings_at + strings.size,
         {:ok, globals} <- index_at(cff, globals_at),
         [top_data | _] <- tops.objects,
         {:ok, top} <- dict(top_data),
         [2] <- operands(top, @charstring_type, [2]),
         [charstrings_at] <- operands(top, @charstrings, nil),
         {:ok, %{objects: [_ | _] = charstrings}} <- index_at(cff, charstrings_at),
         count = length(charstrings),
         {:ok, font_dicts, selection} <- font_dicts(cff, top, count),
         {:ok, charset} <- charset(cff, top, count) do
      {:ok,
       %{
         name: List.first(names.objects) || "Font",
         top: top,
         globals: List.to_tuple(globals.objects),
         globals_index: binary_part(cff, globals_at, globals.size),
         charstrings: List.to_tuple(charstrings),
         font_dicts: font_dicts,
         selection: selection,
         charset: charset
       }}
    else
      _ -> {:error, :malformed}
    end
  end

  defp read(_cff), do: {:error, :malformed}

  defp index_at(cff, offset)
       when is_integer(offset) and offset >= 0 and offset < byte_size(cff),
       do: CFF.parse_index(binary_part(cff, offset, byte_size(cff) - offset))

  defp index_at(_cff, _offset), do: :error

  # A DICT as {operator, operands, operand bytes}, in order. The bytes are kept
  # so that an entry copied unchanged is written as the font had it.
  defp dict(data), do: dict(data, data, 0, [], [])

  defp dict(<<>>, _data, _start, [], entries), do: {:ok, Enum.reverse(entries)}
  defp dict(<<>>, _data, _start, _operands, _entries), do: :error

  defp dict(<<12, escaped, rest::binary>>, data, start, operands, entries),
    do: dict_entry({12, escaped}, 2, rest, data, start, operands, entries)

  defp dict(<<operator, rest::binary>>, data, start, operands, entries) when operator <= 21,
    do: dict_entry(operator, 1, rest, data, start, operands, entries)

  defp dict(bytes, data, start, operands, entries) do
    case CFF.parse_dict_number(bytes) do
      {:ok, number, rest} -> dict(rest, data, start, [number | operands], entries)
      :error -> :error
    end
  end

  defp dict_entry(operator, size, rest, data, start, operands, entries) do
    next = byte_size(data) - byte_size(rest)
    raw = binary_part(data, start, next - size - start)
    dict(rest, data, next, [], [{operator, Enum.reverse(operands), raw} | entries])
  end

  defp operands(dict, operator, default) do
    case List.keyfind(dict, operator, 0) do
      {_operator, operands, _raw} -> operands
      nil -> default
    end
  end

  # A name-keyed font is one Font DICT: its own Private DICT, for every glyph.
  defp font_dicts(cff, top, count) do
    if operands(top, @ros, nil) do
      with [array_at] <- operands(top, @fd_array, nil),
           {:ok, %{objects: [_ | _] = objects}} <- index_at(cff, array_at),
           {:ok, dicts} <- each(objects, &font_dict(cff, &1)),
           [select_at] <- operands(top, @fd_select, nil),
           {:ok, selection} <- selection(cff, select_at, count),
           true <- Enum.all?(Tuple.to_list(selection), &(&1 < length(dicts))) do
        {:ok, List.to_tuple(dicts), selection}
      else
        _ -> :error
      end
    else
      with {:ok, private} <- private(cff, operands(top, @private, [0, 0])),
           do: {:ok, {Map.put(private, :matrix, nil)}, :single}
    end
  end

  defp font_dict(cff, data) do
    with {:ok, dict} <- dict(data),
         {:ok, private} <- private(cff, operands(dict, @private, [0, 0])),
         do: {:ok, Map.put(private, :matrix, operands(dict, @font_matrix, nil))}
  end

  defp private(cff, [size, offset])
       when is_integer(size) and is_integer(offset) and size >= 0 and offset >= 0 and
              offset + size <= byte_size(cff) do
    with {:ok, dict} <- dict(binary_part(cff, offset, size)),
         {:ok, subrs} <- local_subrs(cff, offset, operands(dict, @subrs, nil)),
         [nominal | _] <- operands(dict, @nominal_width, [0]) do
      {:ok, %{private: List.keydelete(dict, @subrs, 0), subrs: subrs, nominal_width: nominal}}
    else
      _ -> :error
    end
  end

  defp private(_cff, _operands), do: :error

  defp local_subrs(_cff, _private_at, nil), do: {:ok, []}

  defp local_subrs(cff, private_at, [offset]) when is_integer(offset) do
    with {:ok, %{objects: objects}} <- index_at(cff, private_at + offset), do: {:ok, objects}
  end

  defp local_subrs(_cff, _private_at, _operands), do: :error

  defp selection(cff, offset, count) when is_integer(offset) and offset >= 0 do
    case cff do
      <<_::binary-size(offset), 0, selected::binary-size(count), _::binary>> ->
        {:ok, selected |> :binary.bin_to_list() |> List.to_tuple()}

      <<_::binary-size(offset), 3, ranges::16, data::binary>> ->
        ranges(data, ranges, count, [])

      _ ->
        :error
    end
  end

  defp selection(_cff, _offset, _count), do: :error

  defp ranges(<<first::16, dict, rest::binary>>, left, count, acc) when left > 0,
    do: ranges(rest, left - 1, count, [{first, dict} | acc])

  defp ranges(<<sentinel::16, _::binary>>, 0, count, [_ | _] = acc) when sentinel == count do
    {selected, start} =
      Enum.reduce(acc, {[], count}, fn {first, dict}, {selected, next} ->
        {[List.duplicate(dict, max(next - first, 0)) | selected], first}
      end)

    selected = List.flatten(selected)

    if start == 0 and length(selected) == count,
      do: {:ok, List.to_tuple(selected)},
      else: :error
  end

  defp ranges(_data, _left, _count, _acc), do: :error

  # Which glyph has which standard name, needed only to find the parts of a
  # composite glyph, so only for a name-keyed font. The two Expert charsets
  # hold no such glyph.
  defp charset(cff, top, count) do
    case {operands(top, @ros, nil), operands(top, @charset, [0])} do
      {[_ | _], _offset} -> {:ok, %{}}
      {nil, [0]} -> {:ok, Map.new(0..min(count - 1, 228), &{&1, &1})}
      {nil, [predefined]} when predefined in [1, 2] -> {:ok, %{}}
      {nil, [offset]} when is_integer(offset) -> charset_at(cff, offset, count)
      _ -> :error
    end
  end

  defp charset_at(cff, offset, count) when offset > 2 and offset < byte_size(cff) do
    <<_::binary-size(offset), format, data::binary>> = cff
    named(format, data, 1, count, %{0 => 0})
  end

  defp charset_at(_cff, _offset, _count), do: :error

  defp named(_format, _data, glyph, count, names) when glyph >= count, do: {:ok, names}

  defp named(0, <<sid::16, rest::binary>>, glyph, count, names),
    do: named(0, rest, glyph + 1, count, Map.put(names, sid, glyph))

  defp named(1, <<sid::16, left, rest::binary>>, glyph, count, names),
    do: named_range(1, sid, left, rest, glyph, count, names)

  defp named(2, <<sid::16, left::16, rest::binary>>, glyph, count, names),
    do: named_range(2, sid, left, rest, glyph, count, names)

  defp named(_format, _data, _glyph, _count, _names), do: :error

  defp named_range(format, sid, left, rest, glyph, count, names) do
    names = Enum.reduce(0..left, names, &Map.put(&2, sid + &1, glyph + &1))
    named(format, rest, glyph + left + 1, count, names)
  end

  # Scale

  @default_matrix [0.001, 0, 0, 0.001, 0, 0]

  # An OpenType font states its scale in head, and its CFF may leave the
  # FontMatrix out. Embedded alone, that CFF would mean 1000 units per em, so
  # a scale it does not state is written.
  #
  # A Font DICT's matrix is applied after the Top DICT's. Both are written as
  # one, in the Font DICT: veraPDF 1.30.2 reads a matrix that follows /ROS in
  # the Top DICT with /ROS's first operand as its scale.
  defp with_scale(font, units_per_em) do
    top = operands(font.top, @font_matrix, nil)
    dicts = Tuple.to_list(font.font_dicts)
    stated? = top != nil or Enum.any?(dicts, & &1.matrix)

    dicts
    |> each(fn font_dict ->
      case matrix(top, font_dict.matrix, stated?, units_per_em) do
        [_, _, _, _, _, _] = matrix -> {:ok, %{font_dict | matrix: matrix}}
        _ -> {:error, :malformed}
      end
    end)
    |> case do
      {:ok, dicts} -> {:ok, %{font | font_dicts: List.to_tuple(dicts)}}
      error -> error
    end
  end

  defp matrix(nil, nil, false, units_per_em) when units_per_em != 1000,
    do: [1 / units_per_em, 0, 0, 1 / units_per_em, 0, 0]

  defp matrix(nil, nil, _stated?, _units_per_em), do: @default_matrix
  defp matrix(top, nil, _stated?, _units_per_em), do: top
  defp matrix(nil, own, _stated?, _units_per_em), do: own

  defp matrix([a, b, c, d, e, f], [g, h, i, j, k, l], _stated?, _units_per_em) do
    [
      a * g + b * i,
      a * h + b * j,
      c * g + d * i,
      c * h + d * j,
      e * g + f * i + k,
      e * h + f * j + l
    ]
  end

  defp matrix(_top, _own, _stated?, _units_per_em), do: nil

  defp check_scale(font, units_per_em, glyphs) do
    right? =
      glyphs
      |> Enum.map(fn {_cid, glyph} -> font_dict_of(font, glyph) end)
      |> Enum.uniq()
      |> Enum.all?(fn index ->
        [a, _, _, d, _, _] = elem(font.font_dicts, index).matrix
        abs(a * units_per_em - 1) < 0.001 and abs(d * units_per_em - 1) < 0.001
      end)

    if right?, do: :ok, else: {:error, :scale}
  end

  # Glyphs

  # {CID, glyph} in CID order, from .notdef on. A glyph no code draws gets a
  # CID that is no code.
  defp arrange(entries, count, rest) do
    coded = [{0, 0} | entries |> Map.delete(0) |> Enum.sort()]
    drawn = MapSet.new(coded, &elem(&1, 1))
    others = Enum.reject(0..(count - 1), &MapSet.member?(drawn, &1))
    needed = length(coded) + length(others)

    cond do
      Enum.any?(coded, fn {_cid, glyph} -> glyph != :empty and glyph >= count end) ->
        {:error, :malformed}

      others == [] ->
        {:ok, coded, true}

      rest == :drop or (rest == :keep and needed > @max_glyphs) ->
        {:ok, coded, false}

      needed > @max_glyphs ->
        {:error, {:too_many_glyphs, needed}}

      true ->
        free = Stream.reject(1..@max_glyphs, &Map.has_key?(entries, &1))
        {:ok, Enum.sort(coded ++ Enum.zip(free, others)), true}
    end
  end

  defp font_dict_of(_font, :empty), do: 0
  defp font_dict_of(%{selection: :single}, _glyph), do: 0
  defp font_dict_of(%{selection: selection}, glyph), do: elem(selection, glyph)

  defp charstrings(font, glyphs) do
    each(glyphs, fn
      {_cid, :empty} ->
        {:ok, Charstring.empty(elem(font.font_dicts, 0).nominal_width)}

      {_cid, glyph} ->
        charstring(font, glyph)
    end)
  end

  # In a name-keyed font, endchar can draw a glyph from two others, which it
  # finds by name. A CID-keyed font has no names, so such a glyph is written
  # out as the outlines of both.
  defp charstring(%{selection: :single} = font, glyph) do
    [private] = Tuple.to_list(font.font_dicts)
    subrs = %{global: font.globals, local: List.to_tuple(private.subrs)}

    part = fn sid ->
      case font.charset do
        %{^sid => index} -> elem(font.charstrings, index)
        _ -> nil
      end
    end

    case Charstring.expand(elem(font.charstrings, glyph), subrs, part) do
      {:ok, charstring} -> {:ok, charstring}
      {:error, :composite} -> {:error, {:composite, glyph}}
      {:error, :malformed} -> {:error, :malformed}
    end
  end

  defp charstring(font, glyph), do: {:ok, elem(font.charstrings, glyph)}

  # Writing

  defp write(font, glyphs, charstrings) do
    header = <<1, 0, 4, 4>>
    names = index([font.name])
    strings = index(["Adobe", "Identity"])
    charset = write_charset(glyphs)
    selection = write_selection(font, glyphs)
    charstrings = index(charstrings)

    # Offsets are written at a fixed size, so the Top DICT's length does not
    # depend on them.
    top_size = byte_size(index([top_dict(font, 0, 0, 0, 0)]))

    charset_at =
      byte_size(header) + byte_size(names) + top_size + byte_size(strings) +
        byte_size(font.globals_index)

    selection_at = charset_at + byte_size(charset)
    charstrings_at = selection_at + byte_size(selection)
    privates_at = charstrings_at + byte_size(charstrings)

    {dicts, {privates, array_at}} =
      font.font_dicts
      |> Tuple.to_list()
      |> Enum.map_reduce({[], privates_at}, fn font_dict, {written, at} ->
        {private, subrs} = write_private(font_dict)
        location = [offset(byte_size(private)), offset(at), <<@private>>]

        {IO.iodata_to_binary([write_matrix(font_dict.matrix), location]),
         {[written, private, subrs], at + byte_size(private) + byte_size(subrs)}}
      end)

    IO.iodata_to_binary([
      header,
      names,
      index([top_dict(font, charset_at, selection_at, charstrings_at, array_at)]),
      strings,
      font.globals_index,
      charset,
      selection,
      charstrings,
      privates,
      index(dicts)
    ])
  end

  defp top_dict(font, charset_at, selection_at, charstrings_at, array_at) do
    kept =
      for operator <- [@paint_type, @font_bbox, @stroke_width],
          found = List.keyfind(font.top, operator, 0),
          do: entry(found)

    IO.iodata_to_binary([
      number(@first_custom_sid),
      number(@first_custom_sid + 1),
      number(0),
      operator(@ros),
      kept,
      number(@max_glyphs + 1),
      operator(@cid_count),
      [offset(charset_at), operator(@charset)],
      [offset(selection_at), operator(@fd_select)],
      [offset(charstrings_at), operator(@charstrings)],
      [offset(array_at), operator(@fd_array)]
    ])
  end

  defp write_matrix(matrix) when matrix == @default_matrix, do: []
  defp write_matrix(matrix), do: [Enum.map(matrix, &number/1), operator(@font_matrix)]

  # Local subroutines follow their Private DICT, at an offset from its start.
  defp write_private(%{private: entries, subrs: []}),
    do: {entries |> Enum.map(&entry/1) |> IO.iodata_to_binary(), <<>>}

  defp write_private(%{private: entries, subrs: subrs}) do
    kept = entries |> Enum.map(&entry/1) |> IO.iodata_to_binary()
    size = byte_size(kept) + byte_size(offset(0)) + 1
    {kept <> offset(size) <> <<@subrs>>, index(subrs)}
  end

  defp write_charset([{0, 0} | glyphs]) do
    ranges =
      glyphs
      |> Enum.map(&elem(&1, 0))
      |> runs(&(&1 == &2 + 1))
      |> Enum.map(fn run -> <<hd(run)::16, length(run) - 1::16>> end)

    IO.iodata_to_binary([2, ranges])
  end

  defp write_selection(font, glyphs) do
    ranges =
      glyphs
      |> Enum.with_index(fn {_cid, glyph}, position -> {position, font_dict_of(font, glyph)} end)
      |> runs(fn {_, dict}, {_, previous} -> dict == previous end)
      |> Enum.map(fn [{position, dict} | _] -> <<position::16, dict>> end)

    IO.iodata_to_binary([3, <<length(ranges)::16>>, ranges, <<length(glyphs)::16>>])
  end

  defp runs(list, continues?) do
    Enum.chunk_while(
      list,
      [],
      fn
        item, [] ->
          {:cont, [item]}

        item, [previous | _] = run ->
          if continues?.(item, previous),
            do: {:cont, [item | run]},
            else: {:cont, Enum.reverse(run), [item]}
      end,
      fn
        [] -> {:cont, []}
        run -> {:cont, Enum.reverse(run), []}
      end
    )
  end

  defp index([]), do: <<0::16>>

  defp index(objects) do
    {offsets, last} = Enum.map_reduce(objects, 1, &{&2, &2 + byte_size(&1)})
    size = last |> :binary.encode_unsigned() |> byte_size()

    IO.iodata_to_binary([
      <<length(objects)::16, size>>,
      Enum.map(offsets, &<<&1::size(size)-unit(8)>>),
      <<last::size(size)-unit(8)>>,
      objects
    ])
  end

  defp entry({operator, _operands, raw}), do: [raw, operator(operator)]

  defp operator({escape, operator}), do: <<escape, operator>>
  defp operator(operator), do: <<operator>>

  defp offset(value), do: <<29, value::32-signed>>

  defp number(value) when is_integer(value), do: offset(value)

  # A real is written as nibbles: digits, a for the point, b and c for E and
  # E-, e for the minus sign, and f to end it.
  defp number(value) when is_float(value) do
    nibbles =
      value
      |> :erlang.float_to_binary([:short])
      |> String.replace("e-", "c")
      |> String.replace("e", "b")
      |> String.replace("-", "e")
      |> String.replace(".", "a")

    padding = if rem(String.length(nibbles), 2) == 0, do: "ff", else: "f"
    <<30>> <> Base.decode16!(nibbles <> padding, case: :lower)
  end

  defp each(list, fun) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, done} ->
      case fun.(item) do
        {:ok, result} -> {:cont, {:ok, [result | done]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, done} -> {:ok, Enum.reverse(done)}
      error -> error
    end
  end
end
