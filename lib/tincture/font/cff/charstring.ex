defmodule Tincture.Font.CFF.Charstring do
  @moduledoc false

  # Follows a Type 2 charstring (Adobe TN 5177) to its end, for one purpose: to
  # find a glyph that endchar builds from two others, and to write it out as
  # one outline. Every other charstring is returned as it was.

  # Standard Encoding codes and the SIDs of their names (Adobe TN 5176,
  # appendix B), as {first code, last code, first SID}.
  @standard_encoding [
    {32, 126, 1},
    {161, 175, 96},
    {177, 180, 111},
    {182, 189, 115},
    {191, 191, 123},
    {193, 200, 124},
    {202, 203, 132},
    {205, 208, 134},
    {225, 225, 138},
    {227, 227, 139},
    {232, 235, 140},
    {241, 241, 144},
    {245, 245, 145},
    {248, 251, 146}
  ]

  @max_depth 10

  @type subrs :: %{global: tuple(), local: tuple()}

  @doc "A charstring that draws nothing and has no width."
  @spec empty(number()) :: binary()
  def empty(nominal_width), do: number(-nominal_width) <> <<14>>

  @doc """
  The charstring, with a glyph built from two others written out in full.

  `part` gives the charstring of the glyph with a standard string's SID, or
  `nil`. Neither error may be embedded: `:malformed` is a charstring that cannot
  be followed to its end, and `:composite` one whose parts cannot be.
  """
  @spec expand(binary(), subrs(), (non_neg_integer() -> binary() | nil)) ::
          {:ok, binary()} | {:error, :malformed | :composite}
  def expand(charstring, subrs, part) do
    case follow(charstring, subrs) do
      {:ok, %{parts: nil}} ->
        {:ok, charstring}

      {:ok, %{parts: [dx, dy, base, accent], width: width, path: []}} ->
        with {:ok, base} <- outline(base, subrs, part),
             {:ok, accent} <- outline(accent, subrs, part) do
          {x, y} = end_point(base)
          path = base ++ moved(accent, dx - x, dy - y)
          {:ok, write(path, width)}
        else
          :error -> {:error, :composite}
        end

      {:ok, _composite_with_an_outline} ->
        {:error, :composite}

      :error ->
        {:error, :malformed}
    end
  end

  defp outline(code, subrs, part) do
    with sid when is_integer(sid) <- standard_sid(code),
         charstring when is_binary(charstring) <- part.(sid),
         {:ok, %{parts: nil, path: path}} <- follow(charstring, subrs) do
      {:ok, path}
    else
      _ -> :error
    end
  end

  defp standard_sid(code) do
    Enum.find_value(@standard_encoding, fn {first, last, sid} ->
      if code in first..last, do: sid + trunc(code) - first
    end)
  end

  # The accent's outline starts from the origin; written after the base's, it
  # starts from where that ends. Every outline starts with a move.
  defp moved([], _dx, _dy), do: []
  defp moved([{21, [x, y]} | rest], dx, dy), do: [{21, [x + dx, y + dy]} | rest]
  defp moved([{22, [x]} | rest], dx, dy), do: [{21, [x + dx, dy]} | rest]
  defp moved([{4, [y]} | rest], dx, dy), do: [{21, [dx, y + dy]} | rest]

  # The width, if there is one, goes before the first operator's arguments.
  defp write(path, width) do
    [{operator, arguments} | rest] = path ++ [{14, []}]
    first = {operator, List.wrap(width) ++ arguments}

    for {operator, arguments} <- [first | rest], into: <<>> do
      Enum.map_join(arguments, &number/1) <> operator(operator)
    end
  end

  defp operator({12, escaped}), do: <<12, escaped>>
  defp operator(operator), do: <<operator>>

  defp number(value) when is_integer(value) and value in -32_768..32_767,
    do: <<28, value::16-signed>>

  defp number(value), do: <<255, round(value * 65_536)::32-signed>>

  # Following

  defp follow(charstring, subrs) do
    state = %{stack: [], hints: 0, width: nil, begun?: false, path: [], parts: nil, store: %{}}

    case run(charstring, state, subrs, 0) do
      {:done, state} -> {:ok, %{state | path: Enum.reverse(state.path)}}
      _ -> :error
    end
  rescue
    # Arithmetic on a stack that is too short, or a division by zero.
    _error in [ArithmeticError, FunctionClauseError, MatchError] -> :error
  end

  defp run(_bytes, _state, _subrs, depth) when depth > @max_depth, do: :error

  # Without an endchar there are no parts, and viewers draw the glyph.
  defp run(<<>>, state, _subrs, 0), do: {:done, state}
  defp run(<<>>, state, _subrs, _depth), do: {:return, state}

  defp run(<<28, value::16-signed, rest::binary>>, state, subrs, depth),
    do: run(rest, push(state, value), subrs, depth)

  defp run(<<255, value::32-signed, rest::binary>>, state, subrs, depth),
    do: run(rest, push(state, fixed(value)), subrs, depth)

  defp run(<<byte, rest::binary>>, state, subrs, depth) when byte in 32..246,
    do: run(rest, push(state, byte - 139), subrs, depth)

  defp run(<<byte, low, rest::binary>>, state, subrs, depth) when byte in 247..250,
    do: run(rest, push(state, (byte - 247) * 256 + low + 108), subrs, depth)

  defp run(<<byte, low, rest::binary>>, state, subrs, depth) when byte in 251..254,
    do: run(rest, push(state, -(byte - 251) * 256 - low - 108), subrs, depth)

  # return
  defp run(<<11, _::binary>>, state, _subrs, depth) when depth > 0, do: {:return, state}

  # callsubr, callgsubr
  defp run(<<operator, rest::binary>>, %{stack: [number | stack]} = state, subrs, depth)
       when operator in [10, 29] do
    table = if operator == 10, do: subrs.local, else: subrs.global
    index = number + bias(tuple_size(table))

    if is_integer(index) and index in 0..(tuple_size(table) - 1)//1 do
      case run(elem(table, index), %{state | stack: stack}, subrs, depth + 1) do
        {:return, state} -> run(rest, state, subrs, depth)
        done_or_error -> done_or_error
      end
    else
      :error
    end
  end

  # hstem, vstem, hstemhm, vstemhm
  defp run(<<operator, rest::binary>>, state, subrs, depth) when operator in [1, 3, 18, 23],
    do: run(rest, stems(state), subrs, depth)

  # hintmask, cntrmask: a stem list may precede them, and the mask follows.
  defp run(<<operator, rest::binary>>, state, subrs, depth) when operator in [19, 20] do
    state = stems(state)
    size = div(state.hints + 7, 8)

    case rest do
      <<_mask::binary-size(size), rest::binary>> -> run(rest, state, subrs, depth)
      _ -> :error
    end
  end

  # rmoveto, hmoveto, vmoveto
  defp run(<<21, rest::binary>>, state, subrs, depth), do: move(21, 2, rest, state, subrs, depth)
  defp run(<<22, rest::binary>>, state, subrs, depth), do: move(22, 1, rest, state, subrs, depth)
  defp run(<<4, rest::binary>>, state, subrs, depth), do: move(4, 1, rest, state, subrs, depth)

  # endchar: with four arguments, the glyph is two others.
  defp run(<<14, _::binary>>, state, _subrs, _depth) do
    {width, arguments} = take_width(state, &(rem(&1, 4) == 1))

    case arguments do
      [] -> {:done, %{state | width: width}}
      [_, _, _, _] -> {:done, %{state | width: width, parts: arguments}}
      _ -> :error
    end
  end

  # The path operators: rlineto, hlineto, vlineto, rrcurveto, rcurveline,
  # rlinecurve, vvcurveto, hhcurveto, vhcurveto, hvcurveto.
  defp run(<<operator, rest::binary>>, %{path: [_ | _]} = state, subrs, depth)
       when operator in [5, 6, 7, 8, 24, 25, 26, 27, 30, 31],
       do: run(rest, draw(state, operator, Enum.reverse(state.stack)), subrs, depth)

  # hflex, flex, hflex1, flex1
  defp run(<<12, operator, rest::binary>>, %{path: [_ | _]} = state, subrs, depth)
       when operator in 34..37,
       do: run(rest, draw(state, {12, operator}, Enum.reverse(state.stack)), subrs, depth)

  # dotsection, which has no effect
  defp run(<<12, 0, rest::binary>>, state, subrs, depth),
    do: run(rest, %{state | stack: []}, subrs, depth)

  defp run(<<12, operator, rest::binary>>, state, subrs, depth) do
    case compute(operator, state.stack, state.store) do
      {stack, store} -> run(rest, %{state | stack: stack, store: store}, subrs, depth)
      :error -> :error
    end
  end

  defp run(_bytes, _state, _subrs, _depth), do: :error

  defp push(state, value), do: %{state | stack: [value | state.stack]}

  defp fixed(value) when rem(value, 65_536) == 0, do: div(value, 65_536)
  defp fixed(value), do: value / 65_536

  defp bias(count) when count < 1240, do: 107
  defp bias(count) when count < 33_900, do: 1131
  defp bias(_count), do: 32_768

  # The first operator that empties the stack may have the width before its
  # own arguments, which an unexpected count shows.
  defp take_width(%{begun?: true} = state, _extra?),
    do: {state.width, Enum.reverse(state.stack)}

  defp take_width(state, extra?) do
    arguments = Enum.reverse(state.stack)
    if extra?.(length(arguments)), do: {hd(arguments), tl(arguments)}, else: {nil, arguments}
  end

  defp stems(state) do
    {width, arguments} = take_width(state, &(rem(&1, 2) == 1))
    hints = state.hints + div(length(arguments), 2)
    %{state | width: width, begun?: true, hints: hints, stack: []}
  end

  defp move(operator, count, rest, state, subrs, depth) do
    {width, arguments} = take_width(state, &(&1 == count + 1))

    if length(arguments) == count do
      state = %{state | width: width, begun?: true}
      run(rest, draw(state, operator, arguments), subrs, depth)
    else
      :error
    end
  end

  defp draw(state, operator, arguments),
    do: %{state | path: [{operator, arguments} | state.path], stack: []}

  # The arithmetic, storage and conditional operators. random has no answer.
  defp compute(3, [b, a | s], store), do: {[truth(a != 0 and b != 0) | s], store}
  defp compute(4, [b, a | s], store), do: {[truth(a != 0 or b != 0) | s], store}
  defp compute(5, [a | s], store), do: {[truth(a == 0) | s], store}
  defp compute(9, [a | s], store), do: {[abs(a) | s], store}
  defp compute(10, [b, a | s], store), do: {[a + b | s], store}
  defp compute(11, [b, a | s], store), do: {[a - b | s], store}
  defp compute(12, [b, a | s], store), do: {[whole(a / b) | s], store}
  defp compute(14, [a | s], store), do: {[-a | s], store}
  defp compute(15, [b, a | s], store), do: {[truth(a == b) | s], store}
  defp compute(18, [_ | s], store), do: {s, store}
  defp compute(20, [i, value | s], store), do: {s, Map.put(store, i, value)}
  defp compute(21, [i | s], store) when is_map_key(store, i), do: {[store[i] | s], store}

  defp compute(22, [v2, v1, s2, s1 | s], store),
    do: {[if(v1 <= v2, do: s1, else: s2) | s], store}

  defp compute(24, [b, a | s], store), do: {[whole(a * b) | s], store}
  defp compute(26, [a | s], store), do: {[whole(:math.sqrt(a)) | s], store}
  defp compute(27, [a | s], store), do: {[a, a | s], store}
  defp compute(28, [b, a | s], store), do: {[a, b | s], store}

  # No max/2 in the guard: the compiler of Elixir 1.16 crashes on it.
  defp compute(29, [i | s], store) when is_integer(i) and s != [] and i < length(s),
    do: {[Enum.at(s, max(i, 0)) | s], store}

  defp compute(30, [j, n | s], store)
       when is_integer(j) and is_integer(n) and n > 0 and n <= length(s) do
    {rolled, rest} = Enum.split(s, n)
    {top, bottom} = Enum.split(rolled, Integer.mod(j, n))
    {bottom ++ top ++ rest, store}
  end

  defp compute(_operator, _stack, _store), do: :error

  defp truth(true), do: 1
  defp truth(false), do: 0

  defp whole(value) when is_float(value) and trunc(value) == value, do: trunc(value)
  defp whole(value), do: value

  # Where an outline ends, from the sum of its moves.
  defp end_point(path) do
    Enum.reduce(path, {0, 0}, fn {operator, arguments}, {x, y} ->
      {dx, dy} = advance(operator, arguments)
      {x + dx, y + dy}
    end)
  end

  defp advance(22, [dx]), do: {dx, 0}
  defp advance(4, [dy]), do: {0, dy}
  defp advance(6, arguments), do: pairs(arguments)

  defp advance(7, arguments) do
    {dy, dx} = pairs(arguments)
    {dx, dy}
  end

  # vvcurveto and hhcurveto: curves that start and end along one axis, with an
  # extra first argument, if any, on the other.
  defp advance(26, arguments) do
    {extra, curves} = take_extra(arguments)

    curves
    |> Enum.chunk_every(4)
    |> Enum.reduce({extra, 0}, fn [dy1, dx2, dy2, dy3], {x, y} ->
      {x + dx2, y + dy1 + dy2 + dy3}
    end)
  end

  defp advance(27, arguments) do
    {extra, curves} = take_extra(arguments)

    curves
    |> Enum.chunk_every(4)
    |> Enum.reduce({0, extra}, fn [dx1, dx2, dy2, dx3], {x, y} ->
      {x + dx1 + dx2 + dx3, y + dy2}
    end)
  end

  defp advance(31, arguments), do: alternating(arguments, :horizontal, {0, 0})
  defp advance(30, arguments), do: alternating(arguments, :vertical, {0, 0})

  # hflex and hflex1 end at the height they started from.
  defp advance({12, 34}, [d1, d2, _y2, d3, d4, d5, d6]), do: {d1 + d2 + d3 + d4 + d5 + d6, 0}

  defp advance({12, 36}, [d1, _y1, d2, _y2, d3, d4, d5, _y5, d6]),
    do: {d1 + d2 + d3 + d4 + d5 + d6, 0}

  defp advance({12, 35}, arguments), do: arguments |> Enum.take(12) |> pairs()

  defp advance({12, 37}, arguments) do
    {first, [last]} = Enum.split(arguments, 10)
    {dx, dy} = pairs(first)
    if abs(dx) > abs(dy), do: {dx + last, 0}, else: {0, dy + last}
  end

  # rmoveto, rlineto, rrcurveto, rcurveline and rlinecurve are all pairs.
  defp advance(_operator, arguments), do: pairs(arguments)

  defp pop([first | rest]), do: {first, rest}

  defp pairs(arguments) do
    arguments
    |> Enum.chunk_every(2)
    |> Enum.reduce({0, 0}, fn
      [dx, dy], {x, y} -> {x + dx, y + dy}
      [dx], {x, y} -> {x + dx, y}
    end)
  end

  defp take_extra([extra | curves] = arguments) when rem(length(arguments), 4) == 1,
    do: {extra, curves}

  defp take_extra(arguments), do: {0, arguments}

  # Curves that start along one axis and end along the other, in turn. The last
  # may have a fifth argument, on the axis it started along.
  defp alternating([], _axis, point), do: point

  defp alternating([d1, dx2, dy2, d3 | rest], axis, {x, y}) do
    {last, rest} = if length(rest) == 1, do: pop(rest), else: {0, rest}

    case axis do
      :horizontal ->
        alternating(rest, :vertical, {x + d1 + dx2 + last, y + dy2 + d3})

      :vertical ->
        alternating(rest, :horizontal, {x + dx2 + d3, y + d1 + dy2 + last})
    end
  end
end
