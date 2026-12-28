defmodule Tincture.PDF.FontEmbed do
  @moduledoc """
  Builds the PDF objects for embedded TrueType and OpenType fonts.

  This is everything between "the document uses these fonts" and "here are the
  PDF objects that carry them": choosing simple vs composite (Type0/CID) fonts,
  giving each character its code, subsetting a TrueType font, having the CFF of
  an OpenType font rebuilt with those codes, computing
  descriptors and widths, and emitting the `ToUnicode` CMap.

  It was extracted from `Tincture.PDF.Serialize`, where 134 of that module's
  174 private functions were reachable from this one entry point. The rest of
  the serializer — pages, content streams, images, the object table — never
  needed any of it, and could not be read without scrolling past it.

  The serializer calls `build_embedded_font_objects_for_streams/4`, which
  returns everything the page and content-stream code needs to reference the
  fonts it produced. `build_embedded_font_objects/3` is the older form of it,
  kept for callers of released versions.
  """

  import Bitwise
  require Logger

  alias Tincture.Font
  alias Tincture.Font.CFF.CIDKeyed
  alias Tincture.PDF
  alias Tincture.PDF.Object
  alias Tincture.Telemetry
  alias Tincture.Unicode

  @sfnt_checksum_magic 0xB1B0AFBA

  # Released with page numbers as its second argument, and still callable by
  # anyone who relied on that, so it keeps them: the pages are translated
  # into the stream keys they name.
  @doc false
  def build_embedded_font_objects(pdf, page_numbers, start_object_id) do
    stream_keys = Enum.map(page_numbers, &{:page, &1})
    build_embedded_font_objects_for_streams(pdf, stream_keys, start_object_id)
  end

  # Font discovery and subsetting run over every content stream to be
  # written, so a font is embedded once for the whole document, with every
  # glyph any stream draws.
  #
  # Form fields add to that, through `opts`:
  #
  #   * `:extra_streams` - `{key, operations}` lists that are not written but
  #     whose text the fonts must draw, such as a field's value and options;
  #   * `:type0` - fonts written as Type0 / Identity-H whatever their text,
  #     because a field's /DA names them;
  #   * `:whole` - fonts embedded whole, without subsetting;
  #   * `:whole_cmap` - fonts with a code for every character of their cmap,
  #     as far as there are codes, because someone may type any of them.
  #
  # With `standard_fonts: true` the text modes also have `:win_ansi_page` for
  # each Latin standard font that draws a character outside ASCII in one of
  # `stream_keys`. It holds for all of them: without an encoding such a font
  # draws "'" as a curly quote, and with one it does not, so a font that had
  # both would show both in one document.
  @doc false
  def build_embedded_font_objects_for_streams(pdf, stream_keys, start_object_id, opts \\ []) do
    whole_cmap = Keyword.get(opts, :whole_cmap, MapSet.new())

    streams =
      Enum.map(stream_keys, &{&1, PDF.stream_operations(pdf, &1)}) ++
        Keyword.get(opts, :extra_streams, [])

    pdf = embed_whole(pdf, Keyword.get(opts, :whole, MapSet.new()))

    # Off unless the serialiser asks: build_embedded_font_objects/3, the
    # published entry point, writes the streams as it always has.
    compress? = Keyword.get(opts, :compress, false)

    type0 = Keyword.get(opts, :type0, MapSet.new())
    {drawn_font_names, usage} = font_usage(streams)
    embedded_font_names = Enum.filter(drawn_font_names, &Map.has_key?(pdf.embedded_fonts, &1))

    {refs, objects, text_modes, next_object_id} =
      Enum.reduce(
        embedded_font_names,
        {%{}, [], %{}, start_object_id},
        fn font_name, {acc_refs, acc_objects, acc_modes, next_id} ->
          embedded_font = Map.fetch!(pdf.embedded_fonts, font_name)
          {codes, texts} = Map.fetch!(usage, font_name)
          unicode_text? = codes == :full_range or font_name in type0
          use_type0? = use_type0_embedded_font?(embedded_font, unicode_text?)

          other_characters =
            if font_name in whole_cmap, do: cmap_characters(embedded_font), else: []

          font_metadata = %{
            font_name: font_name,
            format: Map.get(embedded_font, :format),
            subset: Map.get(embedded_font, :subset)
          }

          {font_object_ref, per_font_objects, next_object_id, text_mode} =
            Telemetry.span([:tincture, :font, :embed], font_metadata, fn ->
              embedded_font = Map.put(embedded_font, :compress?, compress?)

              result =
                if use_type0? or embedded_font.format == :otf do
                  build_coded_font_objects(
                    embedded_font,
                    next_id,
                    drawn_units(embedded_font, Map.keys(texts)),
                    other_characters
                  )
                else
                  build_simple_font_objects(embedded_font, next_id, sorted_codes(codes))
                end

              {_ref, objects, _next, _mode} = result

              measurements = %{
                byte_size: objects |> Enum.map(&stream_iodata/1) |> IO.iodata_length(),
                source_size: byte_size(Map.get(embedded_font, :data, ""))
              }

              {result, measurements}
            end)

          {
            Map.put(acc_refs, font_name, font_object_ref),
            acc_objects ++ per_font_objects,
            Map.put(acc_modes, font_name, text_mode),
            next_object_id
          }
        end
      )

    # A font program, ToUnicode and CIDToGIDMap are {:stream, head, data}, so
    # the serialiser, which asks for them that way, knows them for streams
    # when it encrypts. Anyone else gets the bytes as written, as before.
    objects =
      if Keyword.get(opts, :tagged_streams, false),
        do: objects,
        else: Enum.map(objects, &stream_iodata/1)

    text_modes =
      if Keyword.get(opts, :standard_fonts, false),
        do: Map.merge(win_ansi_modes(pdf, usage), text_modes),
        else: text_modes

    {refs, objects, text_modes, next_object_id}
  end

  defp stream_iodata({:stream, head, data}), do: [head, data, "\nendstream"]
  defp stream_iodata(body), do: body

  # Every character of the font that can be typed.
  defp cmap_characters(%{ttf_metrics: %{cmap_by_code: cmap}}) when is_map(cmap),
    do: cmap |> Map.keys() |> Enum.filter(&scalar_value?/1)

  defp cmap_characters(_embedded_font), do: []

  defp scalar_value?(code),
    do: is_integer(code) and code >= 32 and code <= 0x10FFFF and code not in 0xD800..0xDFFF

  # Embedded whole for this export only: the registered subset mode in the
  # document is left as the caller set it.
  defp embed_whole(%PDF{} = pdf, font_names) do
    fonts =
      Enum.reduce(font_names, pdf.embedded_fonts, fn font_name, fonts ->
        case Map.fetch(fonts, font_name) do
          {:ok, font} -> Map.put(fonts, font_name, %{font | subset: :none})
          :error -> fonts
        end
      end)

    %{pdf | embedded_fonts: fonts}
  end

  @doc false
  def font_names_from_operations(operations) do
    operations
    |> Enum.flat_map(fn
      {:text_at, _x, _y, _text, {font_name, _size}} -> [font_name]
      {:text_at_rotated, _x, _y, _angle_degrees, _text, {font_name, _size}} -> [font_name]
      _ -> []
    end)
    |> Enum.uniq()
  end

  # The *_by_font collectors take a list of {stream_key, operations} and walk
  # every stream in it. They are public, undocumented, so that each can be
  # tested on a hand-built stream list.

  # Text as a content stream shows it. Beyond the modes of Object.format_text/2,
  # {:identity_h, codes} gives the one code of each character above U+FFFF, and
  # of each {character, selector} that is drawn as one glyph.
  @doc false
  def format_text(text, {:identity_h, codes}) do
    encoded =
      for unit <- units(String.to_charlist(text), &is_map_key(codes, &1)),
          into: <<>>,
          do: <<Map.get(codes, unit, unit)::16>>

    "<" <> Base.encode16(encoded) <> ">"
  end

  def format_text(text, text_mode), do: Object.format_text(text, text_mode)

  # Characters, with those pairs `one?` accepts taken together, left to right,
  # as Tincture.Font.Context measures them.
  defp units([base, selector | rest], one?) do
    if Unicode.variation_selector_codepoint?(selector) and one?.({base, selector}),
      do: [{base, selector} | units(rest, one?)],
      else: [base | units([selector | rest], one?)]
  end

  defp units(characters, _one?), do: characters

  # What the texts draw in this font: characters, and sequences.
  defp drawn_units(embedded_font, texts) do
    one? = &(sequence_glyph(embedded_font, &1) != nil)

    texts
    |> Enum.flat_map(&units(String.to_charlist(&1), one?))
    |> Enum.uniq()
  end

  # The one glyph that draws a character and the selector after it: the font's
  # own glyph for the sequence. Failing that, in a TrueType font, the
  # character's usual one, because there a selector drawn by itself would be
  # the missing glyph; a rebuilt CFF font has an empty glyph for it.
  defp sequence_glyph(%{format: format, ttf_metrics: metrics}, {base, _selector} = sequence) do
    case Map.get(metrics, :cmap_non_default_uvs, %{}) do
      %{^sequence => glyph} -> glyph
      _ when format == :ttf -> mapped_cmap_glyph_id_or_nil(metrics.cmap_by_code, base)
      _ -> nil
    end
  end

  # What each font draws, from one walk over the operations: the names of the
  # fonts, in the order they are first used, and for each
  #
  #   {codes, texts}
  #
  # where `codes` has the characters from 32 to 127 as its keys, or is
  # `:full_range` once the font draws one that is not ASCII, and `texts` has
  # its different texts as its keys. A document draws the same words again and
  # again, so a text that the font has drawn is not read a second time, and
  # nothing is made for it. The walk is over the whole document, which stays in
  # use meanwhile: what it leaves for the garbage collector costs more there
  # than anywhere else.
  @doc false
  def font_usage(streams) do
    {names, usage} =
      for {_key, operations} <- streams, operation <- operations, reduce: {[], %{}} do
        acc ->
          case operation do
            {:text_at, _x, _y, text, {font_name, _size}} ->
              add_usage(acc, font_name, text)

            {:text_at_rotated, _x, _y, _angle, text, {font_name, _size}} ->
              add_usage(acc, font_name, text)

            _ ->
              acc
          end
      end

    {Enum.reverse(names), usage}
  end

  defp add_usage({names, usage} = acc, font_name, text) do
    case usage do
      %{^font_name => {_codes, texts}} when is_map_key(texts, text) ->
        acc

      %{^font_name => {codes, texts}} ->
        {names, %{usage | font_name => {add_codes(text, codes), Map.put(texts, text, [])}}}

      _ ->
        {[font_name | names], Map.put(usage, font_name, {add_codes(text, %{}), %{text => []}})}
    end
  end

  # Raises what String.to_charlist/1 raises for a text that is not valid UTF-8.
  defp add_codes(text, codes) do
    case ascii_codes(text, codes) do
      :other ->
        _ = String.to_charlist(text)
        :full_range

      codes ->
        codes
    end
  end

  defp ascii_codes(_text, :full_range), do: :other
  defp ascii_codes(<<>>, codes), do: codes
  defp ascii_codes(<<code, rest::binary>>, codes) when code < 32, do: ascii_codes(rest, codes)

  defp ascii_codes(<<code, rest::binary>>, codes) when code < 128 do
    if is_map_key(codes, code),
      do: ascii_codes(rest, codes),
      else: ascii_codes(rest, Map.put(codes, code, []))
  end

  defp ascii_codes(_text, _codes), do: :other

  # The fields' own streams, which are in the usage too, draw with embedded
  # fonts only.
  defp win_ansi_modes(pdf, usage) do
    for {font_name, {:full_range, _texts}} <- usage,
        not is_map_key(pdf.embedded_fonts, font_name),
        Font.latin_standard_font?(font_name),
        into: %{},
        do: {font_name, :win_ansi_page}
  end

  defp sorted_codes(:full_range), do: []
  defp sorted_codes(codes), do: codes |> Map.keys() |> Enum.sort()

  @doc false
  def texts_by_font(streams) do
    texts =
      for {_key, operations} <- streams, operation <- operations, reduce: [] do
        acc ->
          case operation do
            {:text_at, _x, _y, text, {font_name, _size}} ->
              [{font_name, text} | acc]

            {:text_at_rotated, _x, _y, _angle, text, {font_name, _size}} ->
              [{font_name, text} | acc]

            _ ->
              acc
          end
      end

    Enum.group_by(texts, &elem(&1, 0), &elem(&1, 1))
  end

  @doc false
  def used_char_codes_by_font(streams) do
    {_names, usage} = font_usage(streams)
    Map.new(usage, fn {font_name, {codes, _texts}} -> {font_name, sorted_codes(codes)} end)
  end

  @doc false
  def unicode_text_by_font(streams) do
    {_names, usage} = font_usage(streams)
    Map.new(usage, fn {font_name, {codes, _texts}} -> {font_name, codes == :full_range} end)
  end

  # The font program as it will be embedded - a subset, or the whole font
  # when subsetting is off or fell back - and the font marked accordingly, so
  # that its name carries a subset tag only when the program is a subset.
  #
  # `drawn` is the glyphs the document draws: a subset holds those, whatever
  # rule adds others to them.
  defp with_font_program(embedded_font, drawn) do
    data = maybe_subset_ttf_font_data(embedded_font, drawn)
    {Map.put(embedded_font, :subset_program?, data != Map.fetch!(embedded_font, :data)), data}
  end

  # /Length1 is the program's size "after it has been decoded using the
  # filters specified by the stream's Filter entry" (ISO 32000-1 Table 127),
  # so compressed, /Length and /Length1 differ.
  defp embedded_font_file_object(embedded_font, program) do
    length1 = byte_size(program)
    {data, filter} = Object.flate(program, Map.fetch!(embedded_font, :compress?))
    length = IO.iodata_length(data)

    {:stream, "<< /Length #{length} /Length1 #{length1}#{filter} >>\nstream\n", data}
  end

  defp maybe_subset_ttf_font_data(embedded_font, drawn) do
    data = Map.fetch!(embedded_font, :data)
    subset_mode = Map.get(embedded_font, :subset, :none)
    ttf_metrics = Map.get(embedded_font, :ttf_metrics, %{})

    case subset_mode do
      :none ->
        data

      mode when mode in [:ascii_basic, :used_text] ->
        case ttf_metrics do
          %{
            cmap_by_code: cmap_by_code,
            glyph_offsets: glyph_offsets,
            num_glyphs: num_glyphs,
            index_to_loc_format: index_to_loc_format
          } = metrics
          when is_map(cmap_by_code) and is_list(glyph_offsets) and
                 glyph_offsets != [] and is_integer(num_glyphs) and num_glyphs > 0 and
                 index_to_loc_format in [0, 1] ->
            always = if mode == :ascii_basic, do: Enum.to_list(32..126), else: []

            used_glyph_ids =
              for glyph <- drawn,
                  glyph in 0..(num_glyphs - 1)//1,
                  into: subset_glyph_ids(always, cmap_by_code, num_glyphs),
                  do: glyph

            case subset_ttf_font_data(data, metrics, used_glyph_ids) do
              {:ok, subset_data} when byte_size(subset_data) < byte_size(data) ->
                subset_data

              {:error, :invalid_composite_component_reference} ->
                Logger.warning(
                  "TTF subset fallback to full font for #{Map.get(embedded_font, :name, "unknown")}: invalid composite component reference"
                )

                data

              {:error, :malformed_composite_component_records} ->
                Logger.warning(
                  "TTF subset fallback to full font for #{Map.get(embedded_font, :name, "unknown")}: malformed composite component records"
                )

                data

              _ ->
                data
            end

          _ ->
            data
        end

      _ ->
        data
    end
  end

  defp subset_glyph_ids(codepoints, cmap_by_code, num_glyphs)
       when is_list(codepoints) and is_map(cmap_by_code) and is_integer(num_glyphs) and
              num_glyphs > 0 do
    codepoints
    |> Enum.reduce(MapSet.new([0]), fn codepoint, acc ->
      case Map.get(cmap_by_code, codepoint) do
        glyph_id when is_integer(glyph_id) and glyph_id >= 0 and glyph_id < num_glyphs ->
          MapSet.put(acc, glyph_id)

        _ ->
          acc
      end
    end)
  end

  defp subset_glyph_ids(_codepoints, _cmap_by_code, _num_glyphs), do: MapSet.new([0])

  defp subset_ttf_font_data(data, ttf_metrics, used_glyph_ids)
       when is_binary(data) and is_map(ttf_metrics) and is_map(used_glyph_ids) do
    with {:ok, sfnt_version, table_order, tables} <- parse_sfnt_tables(data),
         {:ok, _loca_table} <- Map.fetch(tables, "loca"),
         {:ok, glyf_table} <- Map.fetch(tables, "glyf"),
         {:ok, subset_glyf_table, subset_loca_table} <-
           subset_ttf_glyf_and_loca(glyf_table, ttf_metrics, used_glyph_ids) do
      updated_tables =
        tables
        |> Map.put("glyf", subset_glyf_table)
        |> Map.put("loca", subset_loca_table)

      {:ok, build_sfnt(sfnt_version, table_order, updated_tables)}
    else
      {:error, :invalid_composite_component_reference} ->
        {:error, :invalid_composite_component_reference}

      {:error, :malformed_composite_component_records} ->
        {:error, :malformed_composite_component_records}

      _ ->
        :error
    end
  end

  defp subset_ttf_font_data(_data, _ttf_metrics, _used_glyph_ids), do: :error

  defp subset_ttf_glyf_and_loca(glyf_table, ttf_metrics, used_glyph_ids)
       when is_binary(glyf_table) and is_map(ttf_metrics) and is_map(used_glyph_ids) do
    with glyph_offsets when is_list(glyph_offsets) <- Map.get(ttf_metrics, :glyph_offsets),
         num_glyphs when is_integer(num_glyphs) and num_glyphs > 0 <-
           Map.get(ttf_metrics, :num_glyphs),
         index_to_loc_format when index_to_loc_format in [0, 1] <-
           Map.get(ttf_metrics, :index_to_loc_format),
         true <- length(glyph_offsets) == num_glyphs + 1,
         last_offset when is_integer(last_offset) and last_offset <= byte_size(glyf_table) <-
           List.last(glyph_offsets),
         {:ok, expanded_used_glyph_ids} <-
           expand_ttf_composite_glyph_ids(glyf_table, glyph_offsets, num_glyphs, used_glyph_ids),
         {:ok, subset_glyf_table, subset_offsets} <-
           subset_glyf_table(
             glyf_table,
             glyph_offsets,
             index_to_loc_format,
             expanded_used_glyph_ids
           ),
         {:ok, subset_loca_table} <- encode_loca_offsets(subset_offsets, index_to_loc_format) do
      _ = last_offset
      {:ok, subset_glyf_table, subset_loca_table}
    else
      {:error, :invalid_composite_component_reference} ->
        {:error, :invalid_composite_component_reference}

      {:error, :malformed_composite_component_records} ->
        {:error, :malformed_composite_component_records}

      _ ->
        :error
    end
  end

  defp subset_ttf_glyf_and_loca(_glyf_table, _ttf_metrics, _used_glyph_ids), do: :error

  defp expand_ttf_composite_glyph_ids(glyf_table, glyph_offsets, num_glyphs, used_glyph_ids)
       when is_binary(glyf_table) and is_list(glyph_offsets) and is_integer(num_glyphs) and
              num_glyphs > 0 and is_map(used_glyph_ids) do
    initial_glyph_ids =
      used_glyph_ids
      |> MapSet.to_list()
      |> Enum.filter(&(is_integer(&1) and &1 >= 0 and &1 < num_glyphs))

    # Looked up by glyph ID for every glyph used, so a tuple.
    do_expand_ttf_composite_glyph_ids(
      glyf_table,
      List.to_tuple(glyph_offsets),
      num_glyphs,
      MapSet.new(initial_glyph_ids),
      initial_glyph_ids
    )
  end

  defp expand_ttf_composite_glyph_ids(_glyf_table, _glyph_offsets, _num_glyphs, _used_glyph_ids),
    do: :error

  defp do_expand_ttf_composite_glyph_ids(
         _glyf_table,
         _glyph_offsets,
         _num_glyphs,
         used_glyph_ids,
         []
       ),
       do: {:ok, used_glyph_ids}

  defp do_expand_ttf_composite_glyph_ids(
         glyf_table,
         glyph_offsets,
         num_glyphs,
         used_glyph_ids,
         [glyph_id | rest_queue]
       ) do
    with {:ok, glyph_data} <- glyph_data_for_id(glyf_table, glyph_offsets, glyph_id) do
      case composite_component_glyph_ids(glyph_data) do
        {:ok, component_glyph_ids} ->
          if Enum.all?(component_glyph_ids, &(is_integer(&1) and &1 >= 0 and &1 < num_glyphs)) do
            {next_used_glyph_ids, next_queue} =
              Enum.reduce(
                component_glyph_ids,
                {used_glyph_ids, rest_queue},
                fn component_glyph_id, {used_acc, queue_acc} ->
                  if MapSet.member?(used_acc, component_glyph_id) do
                    {used_acc, queue_acc}
                  else
                    {MapSet.put(used_acc, component_glyph_id), [component_glyph_id | queue_acc]}
                  end
                end
              )

            do_expand_ttf_composite_glyph_ids(
              glyf_table,
              glyph_offsets,
              num_glyphs,
              next_used_glyph_ids,
              next_queue
            )
          else
            {:error, :invalid_composite_component_reference}
          end

        :error ->
          {:error, :malformed_composite_component_records}
      end
    else
      _ ->
        :error
    end
  end

  defp glyph_data_for_id(glyf_table, glyph_offsets, glyph_id)
       when is_binary(glyf_table) and is_tuple(glyph_offsets) and is_integer(glyph_id) and
              glyph_id >= 0 and glyph_id + 1 < tuple_size(glyph_offsets) do
    case elem(glyph_offsets, glyph_id) do
      start_offset when is_integer(start_offset) ->
        case elem(glyph_offsets, glyph_id + 1) do
          end_offset
          when is_integer(end_offset) and start_offset >= 0 and end_offset >= start_offset and
                 end_offset <= byte_size(glyf_table) ->
            {:ok, binary_part(glyf_table, start_offset, end_offset - start_offset)}

          _ ->
            :error
        end

      _ ->
        :error
    end
  end

  defp glyph_data_for_id(_glyf_table, _glyph_offsets, _glyph_id), do: :error

  # A glyph with no outline is encoded as loca[i] == loca[i+1], i.e. zero bytes
  # of glyph data. This is legal and common - the space character does it, as
  # does every non-marking character. It has no components to follow.
  #
  # Without this clause an empty glyph falls through to the catch-all :error,
  # which aborts the whole subset and silently falls back to embedding the full
  # font. Since almost every real string contains a space, that defeated
  # subsetting for essentially all real text.
  defp composite_component_glyph_ids(<<>>), do: {:ok, []}

  defp composite_component_glyph_ids(<<num_contours::16-signed-big, _rest::binary>> = glyph_data)
       when num_contours >= 0 do
    if byte_size(glyph_data) >= 10 do
      {:ok, []}
    else
      :error
    end
  end

  defp composite_component_glyph_ids(
         <<num_contours::16-signed-big, _x_min::16-signed-big, _y_min::16-signed-big,
           _x_max::16-signed-big, _y_max::16-signed-big, components::binary>>
       )
       when num_contours < 0 do
    parse_composite_component_records(components, [])
  end

  defp composite_component_glyph_ids(_glyph_data), do: :error

  defp parse_composite_component_records(
         <<flags::16-big, glyph_id::16-big, rest::binary>>,
         reverse_components
       ) do
    with {:ok, rest_after_args} <- consume_composite_component_args(rest, flags),
         {:ok, rest_after_transform} <-
           consume_composite_component_transform(rest_after_args, flags),
         {:ok, rest_after_instructions} <-
           consume_composite_component_instructions(rest_after_transform, flags),
         next_components <- [glyph_id | reverse_components] do
      if (flags &&& 0x0020) != 0 do
        parse_composite_component_records(rest_after_instructions, next_components)
      else
        {:ok, Enum.reverse(next_components)}
      end
    else
      _ ->
        :error
    end
  end

  defp parse_composite_component_records(_invalid_components, _reverse_components), do: :error

  defp consume_composite_component_args(rest, flags) when is_binary(rest) and is_integer(flags) do
    arg_bytes = if (flags &&& 0x0001) != 0, do: 4, else: 2

    if byte_size(rest) >= arg_bytes do
      <<_args::binary-size(arg_bytes), remaining::binary>> = rest
      {:ok, remaining}
    else
      :error
    end
  end

  defp consume_composite_component_transform(rest, flags)
       when is_binary(rest) and is_integer(flags) do
    transform_bytes =
      cond do
        (flags &&& 0x0080) != 0 -> 8
        (flags &&& 0x0040) != 0 -> 4
        (flags &&& 0x0008) != 0 -> 2
        true -> 0
      end

    if byte_size(rest) >= transform_bytes do
      <<_transform::binary-size(transform_bytes), remaining::binary>> = rest
      {:ok, remaining}
    else
      :error
    end
  end

  defp consume_composite_component_instructions(rest, flags)
       when is_binary(rest) and is_integer(flags) do
    if (flags &&& 0x0100) != 0 do
      case rest do
        <<instruction_length::16-big, _instructions::binary-size(instruction_length),
          remaining::binary>> ->
          {:ok, remaining}

        _ ->
          :error
      end
    else
      {:ok, rest}
    end
  end

  defp subset_glyf_table(glyf_table, glyph_offsets, index_to_loc_format, used_glyph_ids)
       when is_binary(glyf_table) and is_list(glyph_offsets) and index_to_loc_format in [0, 1] and
              is_map(used_glyph_ids) do
    pairs = Enum.chunk_every(glyph_offsets, 2, 1, :discard)

    result =
      pairs
      |> Enum.with_index()
      |> Enum.reduce_while({[], [0], 0}, fn {[start_offset, end_offset], glyph_id},
                                            {parts_acc, offsets_acc, cursor} ->
        cond do
          not is_integer(start_offset) or not is_integer(end_offset) ->
            {:halt, :error}

          start_offset < 0 or end_offset < start_offset or end_offset > byte_size(glyf_table) ->
            {:halt, :error}

          MapSet.member?(used_glyph_ids, glyph_id) and end_offset > start_offset ->
            glyph_data = binary_part(glyf_table, start_offset, end_offset - start_offset)
            glyph_data = maybe_pad_glyph_data(glyph_data, index_to_loc_format)
            next_cursor = cursor + byte_size(glyph_data)
            {:cont, {[glyph_data | parts_acc], [next_cursor | offsets_acc], next_cursor}}

          true ->
            {:cont, {parts_acc, [cursor | offsets_acc], cursor}}
        end
      end)

    case result do
      :error ->
        :error

      {parts_acc, offsets_acc, _cursor} ->
        subset_glyf_table = parts_acc |> Enum.reverse() |> IO.iodata_to_binary()
        subset_offsets = Enum.reverse(offsets_acc)
        {:ok, subset_glyf_table, subset_offsets}
    end
  end

  defp subset_glyf_table(_glyf_table, _glyph_offsets, _index_to_loc_format, _used_glyph_ids),
    do: :error

  defp maybe_pad_glyph_data(glyph_data, 0) when is_binary(glyph_data) do
    if rem(byte_size(glyph_data), 2) == 0 do
      glyph_data
    else
      <<glyph_data::binary, 0>>
    end
  end

  defp maybe_pad_glyph_data(glyph_data, _index_to_loc_format), do: glyph_data

  defp encode_loca_offsets(offsets, 0) when is_list(offsets) do
    encoded =
      Enum.reduce_while(offsets, [], fn offset, acc ->
        if is_integer(offset) and offset >= 0 and rem(offset, 2) == 0 and div(offset, 2) <= 65_535 do
          {:cont, [<<div(offset, 2)::16-big>> | acc]}
        else
          {:halt, :error}
        end
      end)

    case encoded do
      :error -> :error
      binaries -> {:ok, binaries |> Enum.reverse() |> IO.iodata_to_binary()}
    end
  end

  defp encode_loca_offsets(offsets, 1) when is_list(offsets) do
    encoded =
      offsets
      |> Enum.reduce_while([], fn offset, acc ->
        if is_integer(offset) and offset >= 0 and offset <= 4_294_967_295 do
          {:cont, [<<offset::32-big>> | acc]}
        else
          {:halt, :error}
        end
      end)

    case encoded do
      :error -> :error
      binaries -> {:ok, binaries |> Enum.reverse() |> IO.iodata_to_binary()}
    end
  end

  defp encode_loca_offsets(_offsets, _index_to_loc_format), do: :error

  defp parse_sfnt_tables(
         <<sfnt_version::binary-size(4), num_tables::16-big, _search_range::16-big,
           _entry_selector::16-big, _range_shift::16-big, rest::binary>> = data
       ) do
    required_record_bytes = num_tables * 16

    if byte_size(rest) < required_record_bytes do
      :error
    else
      <<record_bytes::binary-size(required_record_bytes), _::binary>> = rest
      parse_sfnt_table_records(record_bytes, data, sfnt_version, [], %{})
    end
  end

  defp parse_sfnt_tables(_data), do: :error

  defp parse_sfnt_table_records(<<>>, _data, sfnt_version, reverse_table_order, tables) do
    {:ok, sfnt_version, Enum.reverse(reverse_table_order), tables}
  end

  defp parse_sfnt_table_records(
         <<tag::binary-size(4), _checksum::32-big, offset::32-big, length::32-big, rest::binary>>,
         data,
         sfnt_version,
         reverse_table_order,
         tables
       ) do
    data_size = byte_size(data)

    if offset <= data_size and length <= data_size - offset do
      table_data = binary_part(data, offset, length)

      parse_sfnt_table_records(
        rest,
        data,
        sfnt_version,
        [tag | reverse_table_order],
        Map.put(tables, tag, table_data)
      )
    else
      :error
    end
  end

  defp parse_sfnt_table_records(
         _invalid_records,
         _data,
         _sfnt_version,
         _reverse_table_order,
         _tables
       ),
       do: :error

  defp build_sfnt(sfnt_version, table_order, tables)
       when is_binary(sfnt_version) and byte_size(sfnt_version) == 4 and is_list(table_order) and
              is_map(tables) do
    num_tables = length(table_order)
    {search_range, entry_selector, range_shift} = sfnt_search_fields(num_tables)

    header =
      <<sfnt_version::binary-size(4), num_tables::16-big, search_range::16-big,
        entry_selector::16-big, range_shift::16-big>>

    table_dir_size = num_tables * 16
    base_offset = byte_size(header) + table_dir_size

    {reverse_records, reverse_binaries, _next_offset, head_offset, head_length} =
      Enum.reduce(
        table_order,
        {[], [], base_offset, nil, nil},
        fn tag, {rec_acc, bin_acc, offset, head_offset_acc, head_length_acc} ->
          table_data = Map.fetch!(tables, tag)
          length = byte_size(table_data)
          checksum_data = sfnt_table_checksum_data(tag, table_data)
          checksum = sfnt_table_checksum(checksum_data)
          padded_table_data = pad_sfnt_table_data(table_data)
          record = <<tag::binary-size(4), checksum::32-big, offset::32-big, length::32-big>>
          next_offset = offset + byte_size(padded_table_data)
          next_head_offset = if tag == "head", do: offset, else: head_offset_acc
          next_head_length = if tag == "head", do: length, else: head_length_acc

          {[record | rec_acc], [padded_table_data | bin_acc], next_offset, next_head_offset,
           next_head_length}
        end
      )

    sfnt =
      IO.iodata_to_binary([header, Enum.reverse(reverse_records), Enum.reverse(reverse_binaries)])

    apply_sfnt_head_check_sum_adjustment(sfnt, head_offset, head_length)
  end

  defp sfnt_search_fields(num_tables) when is_integer(num_tables) and num_tables > 0 do
    max_power_of_two = highest_power_of_two_leq(num_tables)
    entry_selector = log2_power_of_two(max_power_of_two)
    search_range = max_power_of_two * 16
    range_shift = num_tables * 16 - search_range
    {search_range, entry_selector, range_shift}
  end

  defp sfnt_search_fields(_num_tables), do: {0, 0, 0}

  defp highest_power_of_two_leq(num_tables) when is_integer(num_tables) and num_tables > 0 do
    do_highest_power_of_two_leq(1, num_tables)
  end

  defp do_highest_power_of_two_leq(power, num_tables) when power * 2 <= num_tables do
    do_highest_power_of_two_leq(power * 2, num_tables)
  end

  defp do_highest_power_of_two_leq(power, _num_tables), do: power
  defp log2_power_of_two(1), do: 0

  defp log2_power_of_two(power) when is_integer(power) and power > 1,
    do: 1 + log2_power_of_two(div(power, 2))

  defp pad_sfnt_table_data(table_data) when is_binary(table_data) do
    case rem(byte_size(table_data), 4) do
      0 -> table_data
      remainder -> <<table_data::binary, 0::size((4 - remainder) * 8)>>
    end
  end

  defp sfnt_table_checksum_data("head", table_data) when is_binary(table_data) do
    zero_head_check_sum_adjustment(table_data)
  end

  defp sfnt_table_checksum_data(_tag, table_data) when is_binary(table_data), do: table_data

  defp zero_head_check_sum_adjustment(table_data) when is_binary(table_data) do
    if byte_size(table_data) >= 12 do
      write_u32_big_at(table_data, 8, 0)
    else
      table_data
    end
  end

  defp apply_sfnt_head_check_sum_adjustment(sfnt, head_offset, head_length)
       when is_binary(sfnt) and is_integer(head_offset) and is_integer(head_length) and
              head_offset >= 0 and head_length >= 12 and
              head_offset + head_length <= byte_size(sfnt) do
    sfnt_with_zero_adjustment = write_u32_big_at(sfnt, head_offset + 8, 0)
    checksum = sfnt_table_checksum(sfnt_with_zero_adjustment)
    check_sum_adjustment = @sfnt_checksum_magic - checksum &&& 0xFFFF_FFFF
    write_u32_big_at(sfnt_with_zero_adjustment, head_offset + 8, check_sum_adjustment)
  end

  defp apply_sfnt_head_check_sum_adjustment(sfnt, _head_offset, _head_length), do: sfnt

  defp write_u32_big_at(binary, offset, value)
       when is_binary(binary) and is_integer(offset) and is_integer(value) and offset >= 0 and
              offset + 4 <= byte_size(binary) do
    prefix_size = offset
    suffix_size = byte_size(binary) - offset - 4

    <<prefix::binary-size(prefix_size), _old_value::32-big, suffix::binary-size(suffix_size)>> =
      binary

    <<prefix::binary, value::32-big, suffix::binary>>
  end

  defp sfnt_table_checksum(table_data) when is_binary(table_data) do
    padding =
      case rem(byte_size(table_data), 4) do
        0 -> 0
        rem_bytes -> 4 - rem_bytes
      end

    padded_data =
      if padding == 0 do
        table_data
      else
        <<table_data::binary, 0::size(padding)-unit(8)>>
      end

    sfnt_table_checksum_words(padded_data, 0)
  end

  defp sfnt_table_checksum_words(<<>>, sum), do: sum

  defp sfnt_table_checksum_words(<<word::32-big, rest::binary>>, sum) do
    sfnt_table_checksum_words(rest, sum + word &&& 0xFFFF_FFFF)
  end

  # No /CIDSet. It is optional in PDF 1.7 and deprecated in PDF 2.0, required
  # only by PDF/A-1, and it must identify exactly the CIDs present in the
  # embedded program. Subsetting here falls back to the whole font on several
  # paths (the name then carries no subset tag), and the glyphs a subset
  # keeps are not tracked as CIDs, so the retained set is not reliably
  # knowable at this point - and an inaccurate CIDSet is a conformance
  # failure where an absent one is not. Reinstating it correctly is a
  # prerequisite for PDF/A-1, not for PDF/UA.
  defp embedded_font_descriptor_object(embedded_font, font_file_id) do
    font_name = embedded_pdf_font_name(embedded_font)
    font_file_ref = embedded_font_descriptor_font_file_ref(embedded_font, font_file_id)
    stretch_ref = embedded_font_stretch_ref(embedded_font)
    family_ref = embedded_font_family_ref(embedded_font)
    weight_ref = embedded_font_weight_ref(embedded_font)
    avg_width_ref = embedded_font_avg_width_ref(embedded_font)
    max_width_ref = embedded_font_max_width_ref(embedded_font)
    missing_width_ref = embedded_font_missing_width_ref(embedded_font)
    fs_type_ref = embedded_font_fs_type_ref(embedded_font)
    style_ref = embedded_font_style_ref(embedded_font)
    {x_min, y_min, x_max, y_max} = embedded_font_bbox(embedded_font)

    {ascent, descent, leading, x_height, cap_height} =
      embedded_font_vertical_metrics(embedded_font)

    {flags, italic_angle} = embedded_font_descriptor_style_metrics(embedded_font)
    stem_v = embedded_font_stem_v(embedded_font)
    stem_h = embedded_font_stem_h(embedded_font, stem_v)

    "<< /Type /FontDescriptor /FontName /#{font_name} /Flags #{flags} /FontBBox [#{x_min} #{y_min} #{x_max} #{y_max}]#{stretch_ref}#{family_ref}#{weight_ref}#{avg_width_ref}#{max_width_ref}#{missing_width_ref}#{fs_type_ref}#{style_ref} /ItalicAngle #{Object.num(italic_angle)} /Ascent #{ascent} /Descent #{descent} /Leading #{leading} /XHeight #{x_height} /CapHeight #{cap_height} /StemV #{stem_v} /StemH #{stem_h}#{font_file_ref} >>"
  end

  defp embedded_font_descriptor_font_file_ref(embedded_font, font_file_id) do
    case Map.fetch!(embedded_font, :format) do
      :ttf -> " /FontFile2 #{font_file_id} 0 R"
      :otf -> " /FontFile3 #{font_file_id} 0 R"
    end
  end

  # A TrueType font whose text is all ASCII: one byte per character.
  defp build_simple_font_objects(embedded_font, next_id, used_char_codes) do
    cmap = Map.get(embedded_font.ttf_metrics, :cmap_by_code, %{})
    glyphs = Enum.map(used_char_codes, &mapped_cmap_glyph_id(cmap, &1))
    {embedded_font, program} = with_font_program(embedded_font, glyphs)

    font_file_id = next_id
    descriptor_id = next_id + 1
    font_id = next_id + 2

    objects = [
      embedded_font_file_object(embedded_font, program),
      embedded_font_descriptor_object(embedded_font, font_file_id),
      embedded_font_object(embedded_font, descriptor_id, used_char_codes)
    ]

    {font_id, objects, next_id + 3, :pdf_text}
  end

  # A Type0 font with one two-byte code per character: the character's own
  # number up to U+FFFF, and a code from D800 to DFFF, which no character has,
  # above it. Each code is also the CID. A TrueType font maps it to its glyph
  # with /CIDToGIDMap; an OpenType font is rebuilt so that its charset does.
  # A character and the variation selector after it, drawn as one glyph, have
  # one code between them, from the same range. The designs, and what was
  # measured, are docs/design/0.5.1-glyph-mapping.md and
  # docs/design/0.5.2-subsets-and-field-lines.md.
  defp build_coded_font_objects(embedded_font, next_id, units, other_characters) do
    codes = character_codes!(embedded_font, units, other_characters)
    drawn = drawn_glyphs(embedded_font, codes)

    {embedded_font, font_file, map_object} =
      coded_font_program(embedded_font, codes, drawn, units)

    font_file_id = next_id
    descriptor_id = next_id + 1
    map_ref = if map_object, do: " /CIDToGIDMap #{next_id + 2} 0 R", else: ""
    cid_font_id = if map_object, do: next_id + 3, else: next_id + 2
    to_unicode_id = cid_font_id + 1
    type0_font_id = to_unicode_id + 1

    widths =
      drawn
      |> Enum.map(fn {code, {_glyph, width}} -> {code, width} end)
      |> compact_cid_width_pairs()
      |> Enum.join(" ")

    to_unicode =
      Enum.map(codes, fn {unit, code} ->
        {Base.encode16(<<code::16>>), unit |> unit_characters() |> utf16_hex()}
      end)

    objects =
      [
        font_file,
        embedded_font_descriptor_object(embedded_font, font_file_id),
        map_object,
        cid_font_dictionary(embedded_font, descriptor_id, map_ref, widths),
        to_unicode_cmap_object(to_unicode, Map.fetch!(embedded_font, :compress?)),
        embedded_type0_font_object(embedded_font, cid_font_id, to_unicode_id)
      ]
      |> Enum.reject(&is_nil/1)

    above = for {unit, code} <- codes, unit != code, into: %{}, do: {unit, code}
    text_mode = if above == %{}, do: :identity_h, else: {:identity_h, above}

    {type0_font_id, objects, type0_font_id + 1, text_mode}
  end

  @codes_above_ffff 0xE000 - 0xD800

  # What the document draws gets its codes first: characters above U+FFFF, then
  # sequences. `others`, which someone may type into a field, take what is left
  # above U+FFFF; past that a character has no code, and is not in the map, the
  # widths or /ToUnicode.
  defp character_codes!(embedded_font, units, others) do
    {sequences, characters} = Enum.split_with(units, &is_tuple/1)
    {below, above} = Enum.split_with(characters, &(&1 <= 0xFFFF))
    {others_below, others_above} = Enum.split_with(others, &(&1 <= 0xFFFF))
    count = length(above) + length(sequences)

    if count > @codes_above_ffff do
      raise ArgumentError,
            "font #{inspect(embedded_font.name)} draws #{count} different characters " <>
              "above U+FFFF#{if sequences != [], do: " and variation sequences"}, and one font " <>
              "can draw at most #{@codes_above_ffff}. Register the " <>
              "font under a second name, and draw part of the text with that."
    end

    drawn = MapSet.new(above)
    others_above = others_above |> Enum.reject(&(&1 in drawn)) |> Enum.sort()

    (Enum.sort(above) ++ Enum.sort(sequences) ++ others_above)
    |> Enum.take(@codes_above_ffff)
    |> Enum.with_index(0xD800)
    |> Map.new()
    |> Map.merge(Map.new(below ++ others_below, &{&1, &1}))
  end

  # [{code, {glyph, width}}], in code order. `:empty` is a glyph that draws
  # nothing, which only a rebuilt font has.
  defp drawn_glyphs(embedded_font, codes) do
    %{cmap_by_code: cmap, advance_widths: widths, units_per_em: units_per_em} =
      Map.fetch!(embedded_font, :ttf_metrics)

    widths = List.to_tuple(widths)

    codes
    |> Enum.map(fn {unit, code} ->
      character = unit |> unit_characters() |> hd()

      glyph =
        if is_tuple(unit),
          do: sequence_glyph(embedded_font, unit),
          else: mapped_cmap_glyph_id_or_nil(cmap, character)

      width = &width_for_glyph_id(widths, &1, units_per_em)

      drawn =
        cond do
          glyph != nil ->
            {glyph, width.(glyph)}

          embedded_font.format == :otf and Unicode.zero_advance_codepoint?(character) ->
            {:empty, 0}

          character > 0xFFFF ->
            {0, width.(0)}

          Unicode.zero_advance_codepoint?(character) ->
            {0, 0}

          true ->
            {0, width.(glyph_id_for_char_code(character, cmap))}
        end

      {code, drawn}
    end)
    |> Enum.sort()
  end

  defp unit_characters({base, selector}), do: [base, selector]
  defp unit_characters(character), do: [character]

  # {font, font file object, /CIDToGIDMap object or nil}
  defp coded_font_program(%{format: :ttf} = embedded_font, codes, drawn, units) do
    glyphs = Map.new(drawn, fn {code, {glyph, _width}} -> {code, glyph} end)

    {embedded_font, program} =
      with_font_program(embedded_font, Enum.map(units, &glyphs[codes[&1]]))

    {last, _} = List.last(drawn, {0, nil})

    map =
      for code <- 0..last, into: <<>> do
        <<glyphs
          |> Map.get_lazy(code, fn -> unused_code_glyph(embedded_font, code) end)
          |> normalize_cid_to_gid_value()::16>>
      end

    {embedded_font, embedded_font_file_object(embedded_font, program), cid_to_gid_map_object(map)}
  end

  defp coded_font_program(%{format: :otf} = embedded_font, codes, drawn, _units) do
    %{cmap_by_code: cmap, units_per_em: units_per_em} = embedded_font.ttf_metrics
    entries = Map.new(drawn, fn {code, {glyph, _width}} -> {code, glyph} end)

    entries =
      if embedded_font.subset == :ascii_basic,
        do: cmap |> Map.take(Enum.to_list(32..126)) |> Map.merge(entries),
        else: entries

    rest =
      cond do
        embedded_font.subset != :none -> :drop
        subsetting_forbidden?(embedded_font) -> :require
        true -> :keep
      end

    with {:ok, _version, _order, %{"CFF " => cff}} <- parse_sfnt_tables(embedded_font.data),
         {:ok, program, whole?} <- CIDKeyed.build(cff, units_per_em, entries, rest) do
      {data, filter} = Object.flate(program, Map.fetch!(embedded_font, :compress?))
      head = "<< /Length #{IO.iodata_length(data)} /Subtype /CIDFontType0C#{filter} >>\nstream\n"
      {Map.put(embedded_font, :subset_program?, not whole?), {:stream, head, data}, nil}
    else
      {:error, reason} -> refuse_font!(embedded_font, reason, codes, entries)
      _ -> refuse_font!(embedded_font, :malformed, codes, entries)
    end
  end

  # Codes the text does not use are mapped too, as they always were: the map
  # is a plain array up to the last code.
  defp unused_code_glyph(embedded_font, code),
    do: mapped_cmap_glyph_id(embedded_font.ttf_metrics.cmap_by_code, code)

  defp subsetting_forbidden?(embedded_font) do
    case embedded_font.ttf_metrics do
      %{os2_fs_type: fs_type} when is_integer(fs_type) -> (fs_type &&& 0x0100) != 0
      _ -> false
    end
  end

  @spec refuse_font!(map(), CIDKeyed.reason(), map(), map()) :: no_return()
  defp refuse_font!(embedded_font, reason, codes, entries) do
    raise ArgumentError,
          "font #{inspect(embedded_font.name)} cannot be embedded: " <>
            refusal(reason, codes, entries)
  end

  defp refusal(:malformed, _codes, _entries),
    do:
      "the CFF table of its .otf file is damaged. Use an undamaged copy of the file, or the " <>
        "font's .ttf version."

  defp refusal(:scale, _codes, _entries),
    do:
      "its FontMatrix contradicts its units per em, so its size is not known. Use another " <>
        "version of the font."

  defp refusal({:too_many_glyphs, needed}, _codes, _entries),
    do:
      "its licence forbids subsetting, and embedding all its glyphs for this text takes " <>
        "#{needed}, more than the 65535 a font can hold. Use a font with fewer glyphs, such as " <>
        "one for a single region."

  defp refusal({:composite, glyph}, codes, entries) do
    drawn =
      Enum.find_value(codes, "one of its glyphs", fn {unit, code} ->
        characters = unit_characters(unit)

        if entries[code] == glyph,
          do:
            "its glyph for #{inspect(List.to_string(characters))} " <>
              "(#{Enum.map_join(characters, " ", &"U+#{hex4(&1)}")})"
      end)

    "#{drawn} is built from other glyphs in a way that cannot be followed. Use a newer version " <>
      "of the font, or its .ttf version."
  end

  defp hex4(character), do: character |> Integer.to_string(16) |> String.pad_leading(4, "0")

  defp cid_font_dictionary(embedded_font, descriptor_id, cid_to_gid_map_ref, width_entries) do
    font_name = embedded_pdf_font_name(embedded_font)
    default_width = embedded_cid_default_width(embedded_font)
    width_section = if width_entries == "", do: "", else: " /W [#{width_entries}]"
    subtype = embedded_cid_font_subtype(embedded_font)

    "<< /Type /Font /Subtype /#{subtype} /BaseFont /#{font_name} /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor #{descriptor_id} 0 R#{cid_to_gid_map_ref} /DW #{default_width}#{width_section} >>"
  end

  defp embedded_cid_font_subtype(embedded_font) do
    case Map.fetch!(embedded_font, :format) do
      :ttf -> "CIDFontType2"
      :otf -> "CIDFontType0"
    end
  end

  defp normalize_cid_to_gid_value(glyph_id)
       when is_integer(glyph_id) and glyph_id >= 0 and glyph_id <= 65_535,
       do: glyph_id

  defp normalize_cid_to_gid_value(_glyph_id), do: 0

  defp mapped_cmap_glyph_id(cmap_by_code, codepoint)
       when is_map(cmap_by_code) and is_integer(codepoint) and codepoint >= 0 do
    case Map.get(cmap_by_code, codepoint) do
      glyph_id when is_integer(glyph_id) and glyph_id >= 0 ->
        glyph_id

      _ ->
        0
    end
  end

  defp mapped_cmap_glyph_id(_cmap_by_code, _codepoint), do: 0

  defp mapped_cmap_glyph_id_or_nil(cmap_by_code, codepoint)
       when is_map(cmap_by_code) and is_integer(codepoint) and codepoint >= 0 do
    case Map.get(cmap_by_code, codepoint) do
      glyph_id when is_integer(glyph_id) and glyph_id >= 0 -> glyph_id
      _ -> nil
    end
  end

  defp mapped_cmap_glyph_id_or_nil(_cmap_by_code, _codepoint), do: nil

  defp cid_to_gid_map_object(data) when is_binary(data) do
    compressed = :zlib.compress(data)
    length = byte_size(compressed)
    {:stream, "<< /Length #{length} /Filter /FlateDecode >>\nstream\n", compressed}
  end

  defp embedded_cid_default_width(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{advance_widths: advance_widths, units_per_em: units_per_em}
      when is_list(advance_widths) and is_integer(units_per_em) and units_per_em > 0 ->
        width_for_glyph_id(List.to_tuple(advance_widths), 0, units_per_em)

      _ ->
        600
    end
  end

  defp embedded_type0_font_object(embedded_font, cid_font_id, to_unicode_id) do
    font_name = embedded_pdf_font_name(embedded_font)

    "<< /Type /Font /Subtype /Type0 /BaseFont /#{font_name} /Encoding /Identity-H /DescendantFonts [#{cid_font_id} 0 R] /ToUnicode #{to_unicode_id} 0 R >>"
  end

  defp to_unicode_cmap_object(used_mappings, compress?) do
    mappings = normalize_to_unicode_mappings(used_mappings)
    codespace_ranges = to_unicode_codespace_ranges(mappings)
    {bfrange_entries, bfchar_entries} = compact_to_unicode_mappings(mappings)

    bfrange_sections =
      bfrange_entries
      |> Enum.chunk_every(100)
      |> Enum.map(fn chunk ->
        lines =
          chunk
          |> Enum.map_join("\n", fn {start_src_hex, end_src_hex, start_dst_hex} ->
            "<#{start_src_hex}> <#{end_src_hex}> <#{start_dst_hex}>"
          end)

        ["#{length(chunk)} beginbfrange\n", lines, "\nendbfrange\n"]
      end)

    bfchar_sections =
      bfchar_entries
      |> Enum.chunk_every(100)
      |> Enum.map(fn chunk ->
        lines =
          chunk
          |> Enum.map_join("\n", fn {source_hex, destination_hex} ->
            "<#{source_hex}> <#{destination_hex}>"
          end)

        ["#{length(chunk)} beginbfchar\n", lines, "\nendbfchar\n"]
      end)

    cmap_stream = [
      "/CIDInit /ProcSet findresource begin\n",
      "12 dict begin\n",
      "begincmap\n",
      "/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> def\n",
      "/CMapName /Adobe-Identity-UCS def\n",
      "/CMapType 2 def\n",
      "#{length(codespace_ranges)} begincodespacerange\n",
      Enum.map(codespace_ranges, fn {start_hex, end_hex} -> "<#{start_hex}> <#{end_hex}>\n" end),
      "endcodespacerange\n",
      bfrange_sections,
      bfchar_sections,
      "endcmap\n",
      "CMapName currentdict /CMap defineresource pop\n",
      "end\n",
      "end\n"
    ]

    {cmap_stream, filter} = Object.flate(cmap_stream, compress?)
    length = IO.iodata_length(cmap_stream)
    {:stream, "<< /Length #{length}#{filter} >>\nstream\n", cmap_stream}
  end

  defp normalize_to_unicode_mappings(used_mappings) do
    used_mappings
    |> List.wrap()
    |> Enum.filter(fn
      {source_hex, destination_hex} when is_binary(source_hex) and is_binary(destination_hex) ->
        byte_size(source_hex) in [4, 8] and byte_size(destination_hex) in [4, 8, 12, 16]

      _ ->
        false
    end)
    |> Enum.uniq()
    |> Enum.sort()
    |> case do
      [] -> [{"0000", "0000"}]
      entries -> entries
    end
  end

  defp to_unicode_codespace_ranges(mappings) do
    lengths =
      mappings
      |> Enum.map(fn {source_hex, _destination_hex} -> byte_size(source_hex) end)
      |> Enum.uniq()
      |> Enum.sort()

    Enum.flat_map(lengths, fn
      4 -> [{"0000", "FFFF"}]
      8 -> [{"00000000", "FFFFFFFF"}]
      _ -> []
    end)
  end

  defp compact_to_unicode_mappings(mappings) do
    parsed =
      mappings
      |> Enum.map(fn {source_hex, destination_hex} ->
        %{
          source_hex: source_hex,
          destination_hex: destination_hex,
          source_int: String.to_integer(source_hex, 16),
          destination_int: String.to_integer(destination_hex, 16),
          hex_len: byte_size(source_hex)
        }
      end)
      |> Enum.sort_by(fn entry -> {entry.hex_len, entry.source_int, entry.destination_int} end)

    runs = split_mapping_runs(parsed)

    {ranges, chars} =
      Enum.reduce(runs, {[], []}, fn
        [entry], {ranges_acc, chars_acc} ->
          {ranges_acc, [{entry.source_hex, entry.destination_hex} | chars_acc]}

        [first | _] = run, {ranges_acc, chars_acc} ->
          last = List.last(run)

          {
            [{first.source_hex, last.source_hex, first.destination_hex} | ranges_acc],
            chars_acc
          }
      end)

    {Enum.reverse(ranges), Enum.reverse(chars)}
  end

  defp split_mapping_runs([]), do: []

  defp split_mapping_runs([first | rest]) do
    {run, remaining} = take_mapping_run(rest, first, [first])
    [Enum.reverse(run) | split_mapping_runs(remaining)]
  end

  defp take_mapping_run([], _prev, acc), do: {acc, []}

  # A bfrange line stays within one 256-code block of its source codes, whose
  # bytes other than the last may not differ (Adobe TN 5411 1.4.1), and the
  # last byte of its destination, the UTF-16BE string as written, may not pass
  # 255 (ISO 32000-1 9.10.3). Acrobat Reader discards the whole ToUnicode map
  # when one line breaks either. So a run ends where the next source code or
  # the next destination would start a new block of 256.
  defp take_mapping_run([next | rest] = remaining, prev, acc) do
    if next.hex_len == prev.hex_len and next.source_int == prev.source_int + 1 and
         next.destination_int == prev.destination_int + 1 and
         rem(next.source_int, 256) != 0 and rem(next.destination_int, 256) != 0 do
      take_mapping_run(rest, next, [next | acc])
    else
      {acc, remaining}
    end
  end

  defp compact_cid_width_pairs([]), do: []

  defp compact_cid_width_pairs([{cid, width} | rest]) do
    {run, remaining} = take_cid_width_run(rest, cid, width, [{cid, width}])

    entry =
      case run do
        [{single_cid, single_width}] ->
          "#{single_cid} [#{single_width}]"

        many ->
          {start_cid, run_width} = hd(many)
          {end_cid, _} = List.last(many)
          "#{start_cid} #{end_cid} #{run_width}"
      end

    [entry | compact_cid_width_pairs(remaining)]
  end

  defp take_cid_width_run([], _prev_cid, _width, acc), do: {Enum.reverse(acc), []}

  defp take_cid_width_run([{cid, width} | rest] = remaining, prev_cid, run_width, acc) do
    if cid == prev_cid + 1 and width == run_width do
      take_cid_width_run(rest, cid, run_width, [{cid, width} | acc])
    else
      {Enum.reverse(acc), remaining}
    end
  end

  defp utf16_hex(characters) do
    characters
    |> :unicode.characters_to_binary(:utf8, {:utf16, :big})
    |> Base.encode16(case: :upper)
  end

  defp embedded_font_object(embedded_font, descriptor_id, used_char_codes) do
    font_name = embedded_pdf_font_name(embedded_font)
    {first_char, last_char} = embedded_font_char_range(embedded_font, used_char_codes)
    widths = embedded_font_widths(embedded_font, first_char, last_char)

    "<< /Type /Font /Subtype /TrueType /BaseFont /#{font_name} /Encoding /WinAnsiEncoding /FirstChar #{first_char} /LastChar #{last_char} /Widths [#{widths}] /FontDescriptor #{descriptor_id} 0 R >>"
  end

  # ISO 32000-1 9.6.4: the six-letter tag marks a font subset. So it follows
  # the program embedded, not the :subset option asked for: when subsetting
  # falls back to the whole font - a composite glyph that cannot be followed,
  # a font with no glyf table to cut, a subset no smaller than the
  # font - the name carries no tag.
  defp embedded_pdf_font_name(embedded_font) do
    base_name = embedded_font |> Map.fetch!(:name) |> Object.sanitize_name()

    if Map.get(embedded_font, :subset_program?, false),
      do: "#{subset_prefix(base_name)}+#{base_name}",
      else: base_name
  end

  defp embedded_font_char_range(embedded_font, used_char_codes) do
    case Map.get(embedded_font, :subset, :none) do
      :ascii_basic -> {32, 126}
      :used_text -> used_text_range(used_char_codes)
      _ -> embedded_font_default_char_range(embedded_font)
    end
  end

  defp embedded_font_default_char_range(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{os2_first_char_index: first_char, os2_last_char_index: last_char}
      when is_integer(first_char) and is_integer(last_char) and first_char >= 0 and
             last_char >= first_char and last_char <= 255 and
             not (first_char == 0 and last_char == 0) ->
        {first_char, last_char}

      _ ->
        {32, 255}
    end
  end

  defp used_text_range([]), do: {32, 255}

  defp used_text_range(used_char_codes) do
    {Enum.min(used_char_codes), Enum.max(used_char_codes)}
  end

  defp subset_prefix(seed) do
    value = :erlang.phash2(seed, 308_915_776)
    encode_base26(value, 6, "")
  end

  defp encode_base26(_value, 0, acc), do: acc

  defp encode_base26(value, remaining, acc) do
    digit = rem(value, 26)
    encode_base26(div(value, 26), remaining - 1, <<?A + digit>> <> acc)
  end

  defp embedded_font_bbox(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{font_bbox: {x_min, y_min, x_max, y_max}, units_per_em: units_per_em}
      when is_integer(units_per_em) and units_per_em > 0 ->
        {
          scale_font_unit(x_min, units_per_em),
          scale_font_unit(y_min, units_per_em),
          scale_font_unit(x_max, units_per_em),
          scale_font_unit(y_max, units_per_em)
        }

      %{head_bbox: {x_min, y_min, x_max, y_max}, units_per_em: units_per_em}
      when is_integer(units_per_em) and units_per_em > 0 ->
        {
          scale_font_unit(x_min, units_per_em),
          scale_font_unit(y_min, units_per_em),
          scale_font_unit(x_max, units_per_em),
          scale_font_unit(y_max, units_per_em)
        }

      _ ->
        {0, -200, 1000, 900}
    end
  end

  defp embedded_font_vertical_metrics(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{units_per_em: units_per_em} = ttf_metrics
      when is_integer(units_per_em) and units_per_em > 0 ->
        ascent_source =
          nonzero_metric(Map.get(ttf_metrics, :typo_ascender)) ||
            nonzero_metric(Map.get(ttf_metrics, :hhea_ascender)) ||
            nonzero_metric(Map.get(ttf_metrics, :os2_win_ascent))

        descent_source =
          nonzero_metric(Map.get(ttf_metrics, :typo_descender)) ||
            nonzero_metric(Map.get(ttf_metrics, :hhea_descender)) ||
            case nonzero_metric(Map.get(ttf_metrics, :os2_win_descent)) do
              nil -> nil
              win_descent -> -abs(win_descent)
            end

        leading_source =
          nonzero_metric(Map.get(ttf_metrics, :typo_line_gap)) ||
            nonzero_metric(Map.get(ttf_metrics, :hhea_line_gap))

        x_height_source = Map.get(ttf_metrics, :x_height)
        cap_source = Map.get(ttf_metrics, :cap_height) || ascent_source

        {
          metric_or_default(ascent_source, 800, units_per_em),
          metric_or_default(descent_source, -200, units_per_em),
          metric_or_default(leading_source, 0, units_per_em),
          metric_or_default(x_height_source, 500, units_per_em),
          metric_or_default(cap_source, 700, units_per_em)
        }

      _ ->
        {800, -200, 0, 500, 700}
    end
  end

  defp nonzero_metric(value) when is_integer(value) and value != 0, do: value
  defp nonzero_metric(_value), do: nil

  defp embedded_font_descriptor_style_metrics(embedded_font) do
    ttf_metrics =
      case Map.get(embedded_font, :ttf_metrics) do
        metrics when is_map(metrics) -> metrics
        _ -> %{}
      end

    italic_angle =
      case Map.get(ttf_metrics, :italic_angle) do
        value when is_number(value) -> value * 1.0
        _ -> 0.0
      end

    italic? =
      case Map.get(ttf_metrics, :italic) do
        value when is_boolean(value) -> value or abs(italic_angle) > 0.0001
        _ -> abs(italic_angle) > 0.0001
      end

    fixed_pitch? = Map.get(ttf_metrics, :fixed_pitch) == true

    force_bold? =
      Map.get(ttf_metrics, :bold) == true or
        Map.get(ttf_metrics, :cff_force_bold) == true or
        case Map.get(ttf_metrics, :os2_weight_class) do
          weight when is_integer(weight) and weight >= 700 -> true
          _ -> false
        end

    flags =
      32 + if(italic?, do: 64, else: 0) + if(fixed_pitch?, do: 1, else: 0) +
        if(force_bold?, do: 262_144, else: 0)

    {flags, italic_angle}
  end

  defp embedded_font_stem_v(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{os2_weight_class: weight_class} when is_integer(weight_class) and weight_class > 0 ->
        max(1, round(weight_class / 5))

      %{cff_stem_v: stem_v} when is_integer(stem_v) and stem_v > 0 ->
        stem_v

      %{cff_stem_h: stem_h} when is_integer(stem_h) and stem_h > 0 ->
        stem_h

      %{cff_weight_class: weight_class} when is_integer(weight_class) and weight_class > 0 ->
        max(1, round(weight_class / 5))

      _ ->
        80
    end
  end

  defp embedded_font_stem_h(embedded_font, stem_v)
       when is_integer(stem_v) and stem_v > 0 do
    case Map.get(embedded_font, :ttf_metrics) do
      %{cff_stem_h: stem_h} when is_integer(stem_h) and stem_h > 0 ->
        stem_h

      _ ->
        stem_v
    end
  end

  defp embedded_font_stem_h(_embedded_font, _stem_v), do: 80

  defp embedded_font_stretch_ref(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{os2_width_class: width_class} when is_integer(width_class) ->
        case font_stretch_name(width_class) do
          nil -> ""
          stretch_name -> " /FontStretch /#{stretch_name}"
        end

      _ ->
        ""
    end
  end

  defp embedded_font_family_ref(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{font_family: family} when is_binary(family) and family != "" ->
        " /FontFamily " <> Object.format_text(family)

      _ ->
        ""
    end
  end

  defp embedded_font_weight_ref(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{os2_weight_class: weight_class}
      when is_integer(weight_class) and weight_class >= 1 and weight_class <= 1000 ->
        " /FontWeight #{weight_class}"

      %{cff_weight_class: weight_class}
      when is_integer(weight_class) and weight_class >= 1 and weight_class <= 1000 ->
        " /FontWeight #{weight_class}"

      _ ->
        ""
    end
  end

  defp embedded_font_avg_width_ref(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{os2_avg_char_width: avg_char_width, units_per_em: units_per_em}
      when is_integer(avg_char_width) and is_integer(units_per_em) and units_per_em > 0 ->
        " /AvgWidth #{scale_font_unit(avg_char_width, units_per_em)}"

      _ ->
        ""
    end
  end

  defp embedded_font_max_width_ref(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{hhea_advance_width_max: hhea_max_width, units_per_em: units_per_em}
      when is_integer(hhea_max_width) and hhea_max_width > 0 and is_integer(units_per_em) and
             units_per_em > 0 ->
        " /MaxWidth #{scale_font_unit(hhea_max_width, units_per_em)}"

      %{max_advance_width: max_advance_width, units_per_em: units_per_em}
      when is_integer(max_advance_width) and max_advance_width >= 0 and is_integer(units_per_em) and
             units_per_em > 0 ->
        " /MaxWidth #{scale_font_unit(max_advance_width, units_per_em)}"

      %{advance_widths: advance_widths, units_per_em: units_per_em}
      when is_list(advance_widths) and advance_widths != [] and is_integer(units_per_em) and
             units_per_em > 0 ->
        " /MaxWidth #{scale_font_unit(Enum.max(advance_widths), units_per_em)}"

      _ ->
        ""
    end
  end

  defp embedded_font_missing_width_ref(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{advance_widths: advance_widths, units_per_em: units_per_em} = ttf_metrics
      when is_list(advance_widths) and advance_widths != [] and is_integer(units_per_em) and
             units_per_em > 0 ->
        default_glyph_id = missing_width_glyph_id(ttf_metrics)
        widths = List.to_tuple(advance_widths)
        " /MissingWidth #{width_for_glyph_id(widths, default_glyph_id, units_per_em)}"

      _ ->
        ""
    end
  end

  defp missing_width_glyph_id(ttf_metrics) when is_map(ttf_metrics) do
    cmap_by_code = Map.get(ttf_metrics, :cmap_by_code, %{})

    default_char_candidates =
      [Map.get(ttf_metrics, :os2_default_char), Map.get(ttf_metrics, :os2_break_char)]
      |> Enum.filter(fn value -> is_integer(value) and value >= 0 end)

    if is_map(cmap_by_code) do
      case Enum.find_value(default_char_candidates, fn codepoint ->
             case Map.get(cmap_by_code, codepoint) do
               glyph_id when is_integer(glyph_id) and glyph_id >= 0 -> glyph_id
               _ -> nil
             end
           end) do
        nil -> 0
        glyph_id -> glyph_id
      end
    else
      0
    end
  end

  defp embedded_font_fs_type_ref(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{os2_fs_type: fs_type} when is_integer(fs_type) and fs_type >= 0 ->
        " /FSType #{fs_type}"

      _ ->
        ""
    end
  end

  defp embedded_font_style_ref(embedded_font) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{os2_panose: panose} when is_binary(panose) and byte_size(panose) == 10 ->
        panose_hex = Base.encode16(panose, case: :upper)
        " /Style << /Panose <#{panose_hex}> >>"

      _ ->
        ""
    end
  end

  defp font_stretch_name(1), do: "UltraCondensed"
  defp font_stretch_name(2), do: "ExtraCondensed"
  defp font_stretch_name(3), do: "Condensed"
  defp font_stretch_name(4), do: "SemiCondensed"
  defp font_stretch_name(5), do: "Normal"
  defp font_stretch_name(6), do: "SemiExpanded"
  defp font_stretch_name(7), do: "Expanded"
  defp font_stretch_name(8), do: "ExtraExpanded"
  defp font_stretch_name(9), do: "UltraExpanded"
  defp font_stretch_name(_other), do: nil

  defp embedded_font_widths(embedded_font, first_char, last_char) do
    case Map.get(embedded_font, :ttf_metrics) do
      %{advance_widths: advance_widths, units_per_em: units_per_em} = ttf_metrics
      when is_list(advance_widths) and is_integer(units_per_em) and units_per_em > 0 ->
        cmap_by_code = Map.get(ttf_metrics, :cmap_by_code, %{})
        widths = List.to_tuple(advance_widths)

        first_char..last_char
        |> Enum.map_join(" ", fn char_code ->
          glyph_id = glyph_id_for_char_code(char_code, cmap_by_code)
          width = width_for_glyph_id(widths, glyph_id, units_per_em)
          Integer.to_string(width)
        end)

      _ ->
        default_embedded_widths(first_char, last_char)
    end
  end

  defp glyph_id_for_char_code(char_code, cmap_by_code) when is_map(cmap_by_code) do
    case Map.get(cmap_by_code, char_code, char_code) do
      glyph_id when is_integer(glyph_id) and glyph_id >= 0 -> glyph_id
      _ -> 0
    end
  end

  # The widths are a tuple, since a font of N glyphs is looked up in up to N
  # times: each caller converts the list of the metrics once.
  defp width_for_glyph_id(advance_widths, glyph_id, units_per_em)
       when is_tuple(advance_widths) and is_integer(glyph_id) and glyph_id >= 0 do
    raw_width = if glyph_id < tuple_size(advance_widths), do: elem(advance_widths, glyph_id)

    if is_integer(raw_width) and raw_width >= 0,
      do: max(0, round(raw_width * 1000 / units_per_em)),
      else: 600
  end

  defp default_embedded_widths(first_char, last_char) do
    Enum.map_join(first_char..last_char, " ", fn _ -> "600" end)
  end

  defp metric_or_default(value, _default, units_per_em) when is_integer(value) do
    scale_font_unit(value, units_per_em)
  end

  defp metric_or_default(_value, default, _units_per_em), do: default

  defp scale_font_unit(value, units_per_em) when is_integer(value) and is_integer(units_per_em) do
    round(value * 1000 / units_per_em)
  end

  defp use_type0_embedded_font?(embedded_font, unicode_text?) do
    Map.fetch!(embedded_font, :format) in [:ttf, :otf] and unicode_text?
  end
end
