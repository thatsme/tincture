defmodule Tincture.PDF.Attachment do
  @moduledoc false

  # Files embedded in the document: `Tincture.attach_file/4`.
  #
  # Each takes two objects, the embedded file stream and the file
  # specification naming it. The catalog reaches the specification twice: by
  # /Names /EmbeddedFiles, where a viewer looks to list attachments, and by
  # /AF, which makes it an associated file of the document (ISO 19005-3
  # clause 6.8). An embedded file with neither is in the file and unreachable.

  alias Tincture.PDF
  alias Tincture.PDF.Object

  @options [:mime_type, :relationship, :description, :modified]

  # The values ISO 19005-3 gives /AFRelationship.
  @relationships [
    source: "Source",
    data: "Data",
    alternative: "Alternative",
    supplement: "Supplement",
    unspecified: "Unspecified"
  ]

  # RFC 6838 section 4.2's restricted names, without parameters.
  @mime_type ~r/\A[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]*\/[A-Za-z0-9][A-Za-z0-9!#$&^_.+-]*\z/

  @spec new(term(), term(), keyword(), String.t()) :: PDF.attachment()
  def new(name, data, opts, caller) do
    refuse_unknown_options!(opts, @options, caller)

    %{
      name: name!(name, caller),
      data: data!(data, caller),
      mime_type: opts |> required!(:mime_type, caller) |> mime_type!(caller),
      relationship: opts |> required!(:relationship, caller) |> relationship!(caller),
      description: opts |> Keyword.get(:description) |> description!(caller),
      modified: opts |> Keyword.get(:modified) |> modified!(caller)
    }
  end

  # The objects of every attachment, in the order they were attached, and the
  # number of each one's file specification.
  @spec build([PDF.attachment()], pos_integer(), boolean()) ::
          {[{PDF.attachment(), pos_integer()}], [term()]}
  def build(attachments, start_id, compress?) do
    attachments
    |> Enum.with_index()
    |> Enum.map_reduce([], fn {attachment, index}, objects ->
      stream_id = start_id + index * 2
      pair = [stream_object(attachment, compress?), file_specification(attachment, stream_id)]
      {{attachment, stream_id + 1}, [pair | objects]}
    end)
    |> then(fn {refs, objects} -> {refs, objects |> Enum.reverse() |> Enum.concat()} end)
  end

  @spec catalog_entries([{PDF.attachment(), pos_integer()}]) :: String.t()
  def catalog_entries([]), do: ""

  def catalog_entries(refs) do
    # A name tree's keys are in byte order, of the strings as written: a name
    # outside ASCII is UTF-16BE, so it sorts by those bytes and not by its
    # UTF-8.
    names =
      refs
      |> Enum.sort_by(fn {attachment, _id} -> string_bytes(attachment.name) end)
      |> Enum.map_join(" ", fn {attachment, id} ->
        "#{Object.format_text(attachment.name)} #{id} 0 R"
      end)

    associated = Enum.map_join(refs, " ", fn {_attachment, id} -> "#{id} 0 R" end)

    " /Names << /EmbeddedFiles << /Names [#{names}] >> >> /AF [#{associated}]"
  end

  defp string_bytes(text) do
    case Object.encode_text(text, :pdf_text) do
      {:hex, hex} -> Base.decode16!(hex)
      {:literal, _escaped} -> text
    end
  end

  defp stream_object(attachment, compress?) do
    {data, filter} = Object.flate(attachment.data, compress?)

    modified =
      case attachment.modified do
        nil -> ""
        date_time -> " /ModDate #{Object.format_date(date_time)}"
      end

    # /Size is the file's own size, not the stream's.
    {:stream,
     "<< /Type /EmbeddedFile /Subtype /#{name_token(attachment.mime_type)}" <>
       " /Length #{IO.iodata_length(data)}#{filter}" <>
       " /Params << /Size #{byte_size(attachment.data)}#{modified} >> >>\nstream\n", data}
  end

  defp file_specification(attachment, stream_id) do
    name = Object.format_text(attachment.name)

    description =
      case attachment.description do
        nil -> ""
        text -> " /Desc #{Object.format_text(text)}"
      end

    "<< /Type /Filespec /F #{name} /UF #{name}#{description}" <>
      " /AFRelationship /#{Keyword.fetch!(@relationships, attachment.relationship)}" <>
      " /EF << /F #{stream_id} 0 R /UF #{stream_id} 0 R >> >>"
  end

  # ISO 32000-1 7.3.5: a character that is not regular is written as # and its
  # two hexadecimal digits, and so is # itself.
  defp name_token(text) do
    for <<byte <- text>>, into: "" do
      if byte in ?a..?z or byte in ?A..?Z or byte in ?0..?9 or byte in [?-, ?., ?+, ?_],
        do: <<byte>>,
        else: "#" <> Base.encode16(<<byte>>)
    end
  end

  @spec refuse_unknown_options!(keyword(), [atom()], String.t()) :: :ok
  def refuse_unknown_options!(opts, known, caller) do
    case Tincture.Options.unknown(opts, known) do
      [] ->
        :ok

      unknown ->
        raise ArgumentError, Tincture.Options.message(caller, [{"option", unknown, known}])
    end
  end

  # A reader saves the file under this name, so it names a file and never a
  # path.
  defp name!(name, caller) do
    valid? =
      is_binary(name) and String.valid?(name) and String.trim(name) not in ["", ".", ".."] and
        not (name =~ ~r/[\/\\\x00-\x1F\x7F]/)

    if valid? do
      name
    else
      raise ArgumentError,
            "#{caller} takes a file name, with no path separator or control character, " <>
              "got: #{inspect(name)}"
    end
  end

  defp data!(data, _caller) when is_binary(data), do: data

  defp data!(_data, caller) do
    raise ArgumentError, "#{caller} takes the file's contents as a binary"
  end

  defp required!(opts, key, caller) do
    case Keyword.get(opts, key) do
      nil -> raise ArgumentError, "#{caller} needs #{inspect(key)}. #{why(key)}"
      value -> value
    end
  end

  defp why(:mime_type), do: "Give the file's media type, for example \"text/csv\"."

  defp why(:relationship),
    do: "Give what the file is to the document, one of #{relationship_names()}."

  defp mime_type!(mime_type, caller) do
    if is_binary(mime_type) and mime_type =~ @mime_type do
      mime_type
    else
      raise ArgumentError,
            "#{caller} takes a :mime_type such as \"text/csv\", with no parameters, " <>
              "got: #{inspect(mime_type)}"
    end
  end

  defp relationship!(relationship, caller) do
    if is_atom(relationship) and Keyword.has_key?(@relationships, relationship) do
      relationship
    else
      raise ArgumentError,
            "#{caller} takes a :relationship of #{relationship_names()}, " <>
              "got: #{inspect(relationship)}"
    end
  end

  defp relationship_names,
    do: Enum.map_join(@relationships, ", ", fn {key, _} -> inspect(key) end)

  defp description!(nil, _caller), do: nil

  defp description!(description, caller) do
    if is_binary(description) and String.valid?(description) do
      description
    else
      raise ArgumentError, "#{caller} takes a string :description, got: #{inspect(description)}"
    end
  end

  defp modified!(nil, _caller), do: nil
  defp modified!(%DateTime{} = date_time, _caller), do: date_time

  defp modified!(other, caller) do
    raise ArgumentError, "#{caller} takes a DateTime as :modified, got: #{inspect(other)}"
  end
end
