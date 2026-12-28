defmodule Tincture.PDF.Ops do
  @moduledoc false

  alias Tincture.Font
  alias Tincture.Font.Context
  alias Tincture.PDF
  alias Tincture.PDF.Image
  alias Tincture.PDF.TextExtent
  alias Tincture.Unicode

  @spec set_font(PDF.t(), String.t(), number()) :: PDF.t()
  def set_font(%PDF{} = pdf, font_name, size)
      when is_binary(font_name) and byte_size(font_name) > 0 and is_number(size) and size > 0 do
    if Font.font_available?(font_name) or Map.has_key?(pdf.embedded_fonts, font_name) do
      %PDF{pdf | current_font: {font_name, size}}
    else
      raise ArgumentError, "unknown font: #{font_name}"
    end
  end

  @spec text_at(PDF.t(), number(), number(), String.t()) :: PDF.t()
  def text_at(%PDF{} = pdf, x, y, text)
      when is_number(x) and is_number(y) and is_binary(text) do
    record_missing_glyphs(pdf, text)
    op = {:text_at, x, y, drawn_text(pdf, text), pdf.current_font}
    PDF.append_current_op(pdf, op)
  end

  @spec text_at_rotated(PDF.t(), number(), number(), number(), String.t()) :: PDF.t()
  def text_at_rotated(%PDF{} = pdf, x, y, angle_degrees, text)
      when is_number(x) and is_number(y) and is_number(angle_degrees) and is_binary(text) do
    record_missing_glyphs(pdf, text)
    op = {:text_at_rotated, x, y, angle_degrees, drawn_text(pdf, text), pdf.current_font}
    PDF.append_current_op(pdf, op)
  end

  # Called for every text, and measures nothing: so not Context.from_pdf/1, which
  # goes through every registered font to leave out its kerning.
  defp drawn_text(%PDF{current_font: {font_name, _size}} = pdf, text),
    do: Context.drawn_text(%Context{embedded: pdf.embedded_fonts}, font_name, text)

  @missing_glyphs_key {__MODULE__, :missing_glyphs}

  # W9. A character an embedded font has no glyph for is written as glyph 0
  # and drawn as a blank, which no validator reports. Warned in 0.3.13;
  # refused since 0.4.0. Every public function that draws text runs inside
  # this scope; text_at/4 and text_at_rotated/5 record into it what they
  # draw, so text laid out word by word - a paragraph, a table, a fallback
  # chain - is checked with the font each piece is actually drawn in. A scope
  # opened inside another, as when a layout function calls text_at/4, adds to
  # the outer one, so a call raises once, naming every such character. The
  # raise comes after the call has built its result and before it is
  # returned: the document is a value, so the refused call adds nothing to
  # the one the caller holds.
  @doc false
  @spec check_missing_glyphs((-> result)) :: result when result: term()
  def check_missing_glyphs(fun) when is_function(fun, 0) do
    case Process.get(@missing_glyphs_key) do
      nil ->
        Process.put(@missing_glyphs_key, [])

        try do
          result = fun.()
          @missing_glyphs_key |> Process.get([]) |> Enum.reverse() |> refuse_missing_glyphs()
          result
        after
          Process.delete(@missing_glyphs_key)
        end

      _open ->
        fun.()
    end
  end

  defp record_missing_glyphs(%PDF{current_font: {font_name, _size}} = pdf, text) do
    with recorded when is_list(recorded) <- Process.get(@missing_glyphs_key) do
      missing = missing_glyphs(pdf, font_name, text)
      Process.put(@missing_glyphs_key, Enum.reverse(missing, recorded))
    end

    :ok
  end

  # The one check, for page text and for fields alike: the characters of
  # `text` that the font `font_name` cannot draw, as `{font_name, codepoint}`
  # in the order they occur. In an embedded font these are the ones drawn as
  # glyph 0. A code point with no cmap entry, or one mapped to glyph 0, is
  # drawn with glyph 0 alike: a format 0 cmap lists every byte, with 0 for the
  # ones the font lacks. Every registered embedded font has cmap data: a font
  # without it is refused at registration. In a font that is not embedded they
  # are the ones its encoding lacks (Tincture.Font.draws?/2).
  @doc false
  @spec missing_glyphs(PDF.t(), String.t(), String.t()) :: [{String.t(), non_neg_integer()}]
  def missing_glyphs(%PDF{} = pdf, font_name, text) do
    case Map.get(pdf.embedded_fonts, font_name) do
      %{ttf_metrics: %{cmap_by_code: cmap}} when map_size(cmap) > 0 ->
        for codepoint <- String.to_charlist(text),
            Map.get(cmap, codepoint, 0) == 0,
            not Unicode.default_ignorable?(codepoint),
            do: {font_name, codepoint}

      nil ->
        if Font.ascii?(text), do: [], else: not_encoded(font_name, text)

      _other ->
        []
    end
  end

  defp not_encoded(font_name, text) do
    for codepoint <- String.to_charlist(text),
        not Font.draws?(font_name, codepoint),
        not Unicode.default_ignorable?(codepoint),
        do: {font_name, codepoint}
  end

  defp refuse_missing_glyphs([]), do: :ok

  defp refuse_missing_glyphs(recorded), do: raise(ArgumentError, missing_glyph_message(recorded))

  # The one message, for page text and for fields alike: every character
  # once, grouped by font, in the order first drawn.
  @doc false
  @spec missing_glyph_message([{String.t(), non_neg_integer()}, ...]) :: String.t()
  def missing_glyph_message([_ | _] = recorded) do
    {not_encoded, no_glyph} =
      recorded
      |> Enum.uniq()
      |> Enum.split_with(fn {font_name, _codepoint} -> Font.font_available?(font_name) end)

    Enum.join(no_glyph_message(no_glyph) ++ not_encoded_messages(not_encoded), " ")
  end

  defp not_encoded_messages(missing) do
    for font_name <- missing |> Enum.map(&elem(&1, 0)) |> Enum.uniq() do
      characters = for {^font_name, codepoint} <- missing, do: describe_character(codepoint)

      {kind, encoding} =
        cond do
          Font.latin_standard_font?(font_name) ->
            {"the standard font", "its encoding is WinAnsi"}

          Font.standard_font?(font_name) ->
            {"the standard font", "it has an encoding of its own, reached by ASCII only"}

          true ->
            {"the font", "it is known by its AFM file, and draws ASCII only"}
        end

      them = if length(characters) == 1, do: "the character", else: "the characters"

      "#{kind} #{inspect(font_name)} cannot draw #{Enum.join(characters, ", ")}: #{encoding}. " <>
        "Register a TrueType or OpenType font that has #{them}, and draw the text with it."
    end
  end

  defp no_glyph_message([]), do: []

  defp no_glyph_message(missing) do
    fonts =
      missing
      |> Enum.map(fn {font_name, _codepoint} -> font_name end)
      |> Enum.uniq()
      |> Enum.map_join("; ", fn font_name ->
        characters =
          for {^font_name, codepoint} <- missing, do: describe_character(codepoint)

        "font #{inspect(font_name)} has no glyph for #{Enum.join(characters, ", ")}"
      end)

    tail =
      case missing do
        [_one] ->
          ", which is drawn as a blank. Register a font that covers it, or remove the character."

        _several ->
          ", which are drawn as blanks. Register a font that covers them, or remove the " <>
            "characters."
      end

    [fonts <> tail]
  end

  defp describe_character(codepoint) do
    hex = codepoint |> Integer.to_string(16) |> String.pad_leading(4, "0")
    "#{inspect(<<codepoint::utf8>>, binaries: :as_strings)} (U+#{hex})"
  end

  @spec line(PDF.t(), number(), number(), number(), number(), PDF.paint()) :: PDF.t()
  def line(%PDF{} = pdf, x1, y1, x2, y2, paint \\ :stroke)
      when is_number(x1) and is_number(y1) and is_number(x2) and is_number(y2) do
    PDF.append_current_op(pdf, {:line, x1, y1, x2, y2, normalize_paint(paint)})
  end

  @spec rectangle(PDF.t(), number(), number(), number(), number(), PDF.paint()) :: PDF.t()
  def rectangle(%PDF{} = pdf, x, y, width, height, paint \\ :stroke)
      when is_number(x) and is_number(y) and is_number(width) and is_number(height) do
    PDF.append_current_op(pdf, {:rectangle, x, y, width, height, normalize_paint(paint)})
  end

  @spec circle(PDF.t(), number(), number(), number(), PDF.paint()) :: PDF.t()
  def circle(%PDF{} = pdf, cx, cy, radius, paint \\ :stroke)
      when is_number(cx) and is_number(cy) and is_number(radius) and radius > 0 do
    PDF.append_current_op(pdf, {:circle, cx, cy, radius, normalize_paint(paint)})
  end

  # A path-painting operator ends the path, so a shape can be stroked, filled
  # or both - but only once. Emitting `S` unconditionally, as these did
  # before, made a filled rectangle impossible: the following `f` had no path
  # left to act on and silently did nothing.
  defp normalize_paint(paint)
       when paint in [:stroke, :fill, :fill_and_stroke, :fill_even_odd, :none],
       do: paint

  defp normalize_paint(other) do
    raise ArgumentError,
          "paint must be :stroke, :fill, :fill_and_stroke, :fill_even_odd or :none, " <>
            "got: #{inspect(other)}"
  end

  @spec set_stroke_color(PDF.t(), {number(), number(), number()}) :: PDF.t()
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def set_stroke_color(%PDF{} = pdf, {r, g, b})
      when is_number(r) and is_number(g) and is_number(b) and r >= 0 and r <= 1 and g >= 0 and
             g <= 1 and b >= 0 and b <= 1 do
    PDF.append_current_op(pdf, {:set_stroke_color, {r, g, b}})
  end

  @spec set_fill_color(PDF.t(), {number(), number(), number()}) :: PDF.t()
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def set_fill_color(%PDF{} = pdf, {r, g, b})
      when is_number(r) and is_number(g) and is_number(b) and r >= 0 and r <= 1 and g >= 0 and
             g <= 1 and b >= 0 and b <= 1 do
    PDF.append_current_op(pdf, {:set_fill_color, {r, g, b}})
  end

  @spec set_alpha(PDF.t(), number(), number()) :: PDF.t()
  def set_alpha(%PDF{} = pdf, fill_alpha, stroke_alpha)
      when is_number(fill_alpha) and fill_alpha >= 0 and fill_alpha <= 1 and
             is_number(stroke_alpha) and stroke_alpha >= 0 and stroke_alpha <= 1 do
    PDF.append_current_op(pdf, {:set_alpha, fill_alpha, stroke_alpha})
  end

  # `sh` paints the current clip region rather than a path, so the operation
  # carries the rectangle it should fill and the serialiser wraps it in its own
  # q/re/W n/Q. Doing it here rather than asking the caller to clip keeps the
  # gradient a single reversible step: clipping is state that outlives the call
  # that set it, and a stray clip is invisible until something later fails to
  # draw.
  @spec shading(PDF.t(), number(), number(), number(), number(), map()) :: PDF.t()
  def shading(%PDF{} = pdf, x, y, width, height, %{} = shading)
      when is_number(x) and is_number(y) and is_number(width) and is_number(height) and
             width > 0 and height > 0 do
    PDF.append_current_op(pdf, {:shading, x, y, width, height, shading})
  end

  @spec move_to(PDF.t(), number(), number()) :: PDF.t()
  def move_to(%PDF{} = pdf, x, y) when is_number(x) and is_number(y) do
    PDF.append_current_op(pdf, {:move_to, x, y})
  end

  @spec line_to(PDF.t(), number(), number()) :: PDF.t()
  def line_to(%PDF{} = pdf, x, y) when is_number(x) and is_number(y) do
    PDF.append_current_op(pdf, {:line_to, x, y})
  end

  @spec bezier(PDF.t(), number(), number(), number(), number(), number(), number()) :: PDF.t()
  # credo:disable-for-next-line Credo.Check.Refactor.FunctionArity
  def bezier(%PDF{} = pdf, x1, y1, x2, y2, x3, y3)
      when is_number(x1) and is_number(y1) and is_number(x2) and is_number(y2) and is_number(x3) and
             is_number(y3) do
    PDF.append_current_op(pdf, {:bezier, x1, y1, x2, y2, x3, y3})
  end

  @spec stroke(PDF.t()) :: PDF.t()
  def stroke(%PDF{} = pdf), do: paint_open_path(pdf, :stroke, "stroke/1", ":stroke")

  @spec fill(PDF.t()) :: PDF.t()
  def fill(%PDF{} = pdf), do: paint_open_path(pdf, :fill, "fill/1", ":fill")

  @spec fill_even_odd(PDF.t()) :: PDF.t()
  def fill_even_odd(%PDF{} = pdf),
    do: paint_open_path(pdf, :fill_even_odd, "fill_even_odd/1", ":fill_even_odd")

  @spec clip(PDF.t()) :: PDF.t()
  def clip(%PDF{} = pdf), do: paint_open_path(pdf, :clip, "clip/1", ":none")

  @spec clip_even_odd(PDF.t()) :: PDF.t()
  def clip_even_odd(%PDF{} = pdf),
    do: paint_open_path(pdf, :clip_even_odd, "clip_even_odd/1", ":none")

  # A painting or clipping operator with no path open is invalid where it is
  # written (ISO 32000-1 §8.2, Figure 9): viewers skip it, so it never did
  # anything, and the usual cause is a shape that already painted itself
  # with its default :stroke. It is refused, with a message naming the fix.
  defp paint_open_path(%PDF{} = pdf, op, function, paint) do
    if path_open?(PDF.stream_operations(pdf, PDF.current_stream(pdf))) do
      PDF.append_current_op(pdf, op)
    else
      raise ArgumentError,
            "Tincture.#{function} was called with no open path, so there is nothing to " <>
              "#{if op in [:clip, :clip_even_odd], do: "clip to", else: "paint"}. A shape " <>
              "paints itself: pass its own paint argument (for example " <>
              "rectangle(pdf, x, y, w, h, #{paint})) instead, or start a path with move_to/3."
    end
  end

  # The path is open after move_to, line_to, bezier, or a shape drawn with
  # paint: :none, and closed by any painting or clipping operator - including
  # the one a shape writes for itself. Everything else leaves it as it was.
  # Also read by form XObjects, at the end of a callback and at a placement.
  @spec path_open?([PDF.op()]) :: boolean()
  def path_open?(ops) do
    {open?} =
      ops
      |> Enum.reverse()
      |> Enum.find_value({false}, fn op ->
        case path_kind(op) do
          :construction -> {true}
          :paint -> {false}
          nil -> nil
        end
      end)

    open?
  end

  defp path_kind({path_op, _x, _y}) when path_op in [:move_to, :line_to], do: :construction
  defp path_kind({:bezier, _x1, _y1, _x2, _y2, _x3, _y3}), do: :construction
  defp path_kind({:line, _x1, _y1, _x2, _y2, paint}), do: shape_kind(paint)
  defp path_kind({:rectangle, _x, _y, _w, _h, paint}), do: shape_kind(paint)
  defp path_kind({:circle, _cx, _cy, _r, paint}), do: shape_kind(paint)

  defp path_kind(op) when op in [:stroke, :fill, :fill_even_odd, :clip, :clip_even_odd],
    do: :paint

  defp path_kind(_op), do: nil

  defp shape_kind(:none), do: :construction
  defp shape_kind(_paint), do: :paint

  # A content tag or an artifact that closes while a path started inside it
  # is still open would write its EMC inside the path object (ISO 32000-1,
  # Figure 9). The open is checked by refuse_open_path/3; this checks the
  # close, and the call is refused. Without it the serialiser would end the
  # path with `n` before the EMC, and a paint after the tag would paint
  # nothing. A tag or artifact cannot open inside a form XObject, so the
  # current stream here is always a page's.
  @doc false
  @spec refuse_closed_over_path(PDF.t(), String.t(), String.t()) :: :ok
  def refuse_closed_over_path(%PDF{} = pdf, closed, block) do
    if path_started_inside_marked_content?(PDF.stream_operations(pdf, PDF.current_stream(pdf))) do
      raise ArgumentError,
            "#{closed} with a path still open, so its end would be written inside the " <>
              "path, where PDF does not allow it. Paint the path with stroke/1, fill/1 or " <>
              "clip/1 before the #{block} closes."
    end

    :ok
  end

  # Whether the path was open when the closing tag opened is read from the
  # operations already recorded, so nothing is stored for it. From the open
  # path's first construction operator on, a BDC means the innermost open tag
  # opened inside the path, which refuse_open_path/3 refuses at the open,
  # and an EMC means an inner tag has already closed over the path, which is
  # refused there. With neither, the tag closing now is the first to close
  # over a path started inside it.
  defp path_started_inside_marked_content?(ops) do
    ops
    |> Enum.reverse()
    |> Enum.take_while(&(path_kind(&1) != :paint))
    |> Enum.reverse()
    |> Enum.drop_while(&(path_kind(&1) != :construction))
    |> case do
      [] -> false
      since_path_start -> not Enum.any?(since_path_start, &marked_content?/1)
    end
  end

  defp marked_content?({:begin_marked_content, _tag, _mcid}), do: true
  defp marked_content?({:begin_artifact}), do: true
  defp marked_content?({:begin_artifact, _type}), do: true
  defp marked_content?({:begin_replacement_text, _text}), do: true
  defp marked_content?({:end_marked_content}), do: true
  defp marked_content?(_op), do: false

  # Where a point of text that is laid out unrotated is drawn, when the text is
  # turned by `degrees` about `origin`.
  @doc false
  @spec turned({number(), number()}, {number(), number()}, number()) :: {number(), number()}
  def turned(point, origin, degrees) when degrees == 0 or point == origin, do: point

  def turned({x, y}, {origin_x, origin_y}, degrees) do
    {cos_a, sin_a} = TextExtent.direction(degrees)
    {dx, dy} = {x - origin_x, y - origin_y}
    {origin_x + dx * cos_a - dy * sin_a, origin_y + dx * sin_a + dy * cos_a}
  end

  # A path object may hold only path construction until it is painted (ISO
  # 32000-1, Figure 9). Text, an image, a gradient, a q or Q, or marked
  # content written while a path is open lands inside it. Colour and line
  # settings do not: they are written before the path (PathState). The call
  # is refused, in the current stream, a page's or a form XObject's.
  @doc false
  @spec refuse_open_path(PDF.t(), String.t(), String.t()) :: :ok
  def refuse_open_path(%PDF{} = pdf, caller, what) do
    if path_open?(PDF.stream_operations(pdf, PDF.current_stream(pdf))) do
      raise ArgumentError,
            "#{caller} was called while a path is open, so #{what} would be written " <>
              "inside the path, where PDF does not allow it. A path holds only path " <>
              "construction until stroke/1, fill/1 or clip/1 paints it, or a shape's own " <>
              "paint argument does: paint the path first, or draw this before starting it."
    end

    :ok
  end

  # A page left, or a document exported, with a path nothing painted would end
  # its content stream inside the path object. The call is refused. Every
  # caller is itself refused inside a form XObject, so the stream is the page.
  @doc false
  @spec refuse_unpainted_path(PDF.t(), String.t()) :: :ok
  def refuse_unpainted_path(%PDF{} = pdf, caller) do
    if path_open?(PDF.page_operations(pdf, pdf.current_page)) do
      raise ArgumentError,
            "#{caller} was called while a path is open on page #{pdf.current_page} that " <>
              "nothing has painted. A path draws nothing until stroke/1, fill/1 or clip/1 " <>
              "paints it. Paint it, or remove it."
    end

    :ok
  end

  @spec set_line_width(PDF.t(), number()) :: PDF.t()
  def set_line_width(%PDF{} = pdf, width) when is_number(width) and width >= 0 do
    PDF.append_current_op(pdf, {:set_line_width, width})
  end

  @spec set_line_cap(PDF.t(), 0 | 1 | 2) :: PDF.t()
  def set_line_cap(%PDF{} = pdf, cap) when cap in [0, 1, 2] do
    PDF.append_current_op(pdf, {:set_line_cap, cap})
  end

  @spec set_line_join(PDF.t(), 0 | 1 | 2) :: PDF.t()
  def set_line_join(%PDF{} = pdf, join) when join in [0, 1, 2] do
    PDF.append_current_op(pdf, {:set_line_join, join})
  end

  @spec set_dash(PDF.t(), [number()], number()) :: PDF.t()
  def set_dash(%PDF{} = pdf, pattern, phase)
      when is_list(pattern) and pattern != [] and is_number(phase) and phase >= 0 do
    if Enum.all?(pattern, &is_number/1) do
      PDF.append_current_op(pdf, {:set_dash, pattern, phase})
    else
      raise ArgumentError, "dash pattern must contain only numbers"
    end
  end

  @spec set_miter_limit(PDF.t(), number()) :: PDF.t()
  def set_miter_limit(%PDF{} = pdf, limit) when is_number(limit) and limit > 0 do
    PDF.append_current_op(pdf, {:set_miter_limit, limit})
  end

  @spec save_state(PDF.t()) :: PDF.t()
  def save_state(%PDF{} = pdf) do
    PDF.append_current_op(pdf, :save_state)
  end

  @spec restore_state(PDF.t()) :: PDF.t()
  def restore_state(%PDF{} = pdf) do
    PDF.append_current_op(pdf, :restore_state)
  end

  @spec image_jpeg(PDF.t(), number(), number(), number(), number(), Path.t()) :: PDF.t()
  def image_jpeg(%PDF{} = pdf, x, y, width, height, path)
      when is_number(x) and is_number(y) and is_number(width) and width > 0 and is_number(height) and
             height > 0 and is_binary(path) do
    image = Image.load_jpeg!(path)
    {pdf, image_id} = PDF.register_image(pdf, image)
    PDF.append_current_op(pdf, {:image, x, y, width, height, image_id})
  end

  @spec image_png(PDF.t(), number(), number(), number(), number(), Path.t()) :: PDF.t()
  def image_png(%PDF{} = pdf, x, y, width, height, path)
      when is_number(x) and is_number(y) and is_number(width) and width > 0 and is_number(height) and
             height > 0 and is_binary(path) do
    image = Image.load_png!(path)
    {pdf, image_id} = PDF.register_image(pdf, image)
    PDF.append_current_op(pdf, {:image, x, y, width, height, image_id})
  end
end
