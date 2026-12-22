defmodule Tincture.PDF.Facturx do
  @moduledoc false

  # Factur-X (ZUGFeRD): the invoice XML embedded as the standard requires, and
  # the XMP that announces it. The values are those of the Factur-X 1.10
  # specification; docs/design/facturx.md gives the chapters.
  #
  # Nothing here validates the invoice. The XML is read only as far as its
  # guideline identifier, which names the profile.

  alias Tincture.PDF
  alias Tincture.PDF.Attachment

  @options [:modified, :relationship]

  @mime_type "text/xml"
  @namespace "urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#"
  @invoice_namespace "urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100"

  @factur_x "factur-x.xml"
  @xrechnung "xrechnung.xml"

  # Each guideline identifier, with fx:ConformanceLevel, the file name,
  # fx:Version, and the relationships allowed, the default first. German usage
  # requires Alternative from BASIC up; French usage allows Source and Data as
  # well (chapter 6.2.2).
  @profiles [
    {"urn:factur-x.eu:1p0:minimum", "MINIMUM", @factur_x, "1.0", [:data]},
    {"urn:factur-x.eu:1p0:basicwl", "BASIC WL", @factur_x, "1.0", [:data]},
    {"urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:basic", "BASIC", @factur_x, "1.0",
     [:alternative, :source, :data]},
    {"urn:cen.eu:en16931:2017", "EN 16931", @factur_x, "1.0", [:alternative, :source, :data]},
    {"urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:extended", "EXTENDED", @factur_x,
     "1.0", [:alternative, :source, :data]},
    {"urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0", "XRECHNUNG",
     @xrechnung, "3.0", [:alternative]}
  ]

  # France's profile for a CII file sent on its own. Inside a PDF the same
  # invoice declares EXTENDED (XP Z12-012 version 1.5, Annex A, BT-24).
  @extended "urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:extended"
  @extended_ctc_fr "urn:cen.eu:en16931:2017#conformant#urn.cpro.gouv.fr:1p0:extended-ctc-fr"

  @spec attachment(term(), keyword(), String.t()) :: PDF.attachment()
  def attachment(xml, opts, caller) do
    Attachment.refuse_unknown_options!(opts, @options, caller)

    unless is_binary(xml) do
      raise ArgumentError, "#{caller} takes the invoice XML as a binary"
    end

    {_id, level, file_name, version, relationships} = profile!(xml, caller)

    if Keyword.get(opts, :modified) == nil do
      raise ArgumentError,
            "#{caller} needs :modified, a DateTime: the invoice XML's modification date. " <>
              "Factur-X asks for it, and it is never taken from the clock."
    end

    relationship = relationship!(opts, level, relationships, caller)

    file_name
    |> Attachment.new(
      xml,
      [mime_type: @mime_type, relationship: relationship, modified: opts[:modified]],
      caller
    )
    |> Map.put(:facturx, %{conformance_level: level, version: version})
  end

  # The document's invoice attachment, or nil.
  @spec find(PDF.t()) :: PDF.attachment() | nil
  def find(%PDF{} = pdf), do: Enum.find(pdf.attachments, & &1[:facturx])

  # Exactly one invoice (BR-HYBRID-16): no second one, and no other file under
  # either name a receiver looks for the invoice by.
  @spec refuse_second_invoice!([PDF.attachment()], String.t()) :: :ok
  def refuse_second_invoice!(attachments, caller) do
    named = Enum.count(attachments, &(&1.name in [@factur_x, @xrechnung]))

    if named > 1 and Enum.any?(attachments, & &1[:facturx]) do
      raise ArgumentError,
            "#{caller}: a Factur-X document carries exactly one invoice, and this one would " <>
              "have two files among #{@factur_x} and #{@xrechnung}"
    end

    :ok
  end

  # Why the document cannot be exported as Factur-X, or nil. PDF/A-3 is the
  # only container allowed that Tincture writes (BR-HYBRID-02).
  @spec violation(PDF.t()) :: String.t() | nil
  def violation(%PDF{pdf_a: {3, _level}}), do: nil

  def violation(%PDF{} = pdf) do
    if find(pdf) do
      "this document carries a Factur-X invoice, which has to be PDF/A-3 (Factur-X rule " <>
        "BR-HYBRID-02). Call set_pdf_a/2 with :a3a, :a3b or :a3u; :a3a is the one Factur-X " <>
        "recommends, for a tagged document."
    end
  end

  @spec xmp_properties(PDF.attachment() | nil) :: String.t()
  def xmp_properties(nil), do: ""

  def xmp_properties(%{name: name, facturx: facturx}) do
    """
        <rdf:Description rdf:about="" xmlns:fx="#{@namespace}">
          <fx:DocumentType>INVOICE</fx:DocumentType>
          <fx:DocumentFileName>#{name}</fx:DocumentFileName>
          <fx:Version>#{facturx.version}</fx:Version>
          <fx:ConformanceLevel>#{facturx.conformance_level}</fx:ConformanceLevel>
        </rdf:Description>
    """
  end

  # The PDF/A extension schema describing those properties: an entry of the
  # pdfaExtension:schemas bag. The wording is the specification's.
  @spec extension_schema() :: map()
  def extension_schema do
    %{
      namespace: @namespace,
      prefix: "fx",
      name: "Factur-X PDFA Extension Schema",
      properties: [
        {"DocumentFileName", "Text", "external", "The name of the embedded XML document"},
        {"DocumentType", "Text", "external",
         "The type of the hybrid document in capital letters, e.g. INVOICE or ORDER"},
        {"Version", "Text", "external",
         "The actual version of the standard applying to the embedded XML document"},
        {"ConformanceLevel", "Text", "external",
         "The conformance level of the embedded XML document"}
      ]
    }
  end

  defp relationship!(opts, level, [default | _] = allowed, caller) do
    relationship = Keyword.get(opts, :relationship) || default

    if relationship in allowed do
      relationship
    else
      raise ArgumentError,
            "#{caller}: the profile #{level} allows a :relationship of " <>
              "#{Enum.map_join(allowed, ", ", &inspect/1)}, got: #{inspect(relationship)}"
    end
  end

  ## Reading the profile

  defp profile!(xml, caller) do
    text = markup(xml, caller)
    refuse_other_root!(text, caller)
    id = guideline!(text, caller)

    List.keyfind(@profiles, id, 0) || refuse_guideline!(id, caller)
  end

  @spec refuse_guideline!(String.t(), String.t()) :: no_return()
  defp refuse_guideline!(@extended_ctc_fr, caller) do
    raise ArgumentError,
          "#{caller}: the invoice's guideline identifier is EXTENDED-CTC-FR's, " <>
            "#{inspect(@extended_ctc_fr)}, which is for an XML file sent on its own. In a " <>
            "Factur-X PDF the same invoice has to name EXTENDED, #{inspect(@extended)} " <>
            "(XP Z12-012, Annex A). Tincture embeds the XML as given, so whatever produces it " <>
            "has to write that identifier."
  end

  defp refuse_guideline!(id, caller) do
    raise ArgumentError,
          "#{caller}: the invoice's guideline identifier #{inspect(id)} is not a Factur-X " <>
            "profile Tincture knows. It knows:\n" <>
            Enum.map_join(@profiles, "\n", fn {id, level, _, _, _} -> "  #{level}: #{id}" end)
  end

  # The XML less its comments, processing instructions and CDATA sections: a
  # commented-out identifier is not the invoice's. Each is found by a plain
  # search, since an invoice can carry megabytes of embedded documents. A
  # document type declaration is refused: it can define entities, so the text
  # would not be what it says.
  defp markup(xml, caller), do: markup(xml, [], caller)

  defp markup(rest, acc, caller) do
    case :binary.match(rest, ["<!--", "<?", "<![CDATA[", "<!DOCTYPE"]) do
      :nomatch ->
        [rest | acc] |> Enum.reverse() |> IO.iodata_to_binary()

      {at, length} ->
        <<before::binary-size(at), opening::binary-size(length), after_opening::binary>> = rest
        markup(skip!(opening, after_opening, caller), [before | acc], caller)
    end
  end

  defp skip!("<!DOCTYPE", _rest, caller) do
    raise ArgumentError, "#{caller}: the invoice XML has a document type declaration"
  end

  defp skip!(opening, rest, caller) do
    closing = %{"<!--" => "-->", "<?" => "?>", "<![CDATA[" => "]]>"}[opening]

    case :binary.split(rest, closing) do
      [_skipped, remaining] -> remaining
      [_unclosed] -> raise ArgumentError, "#{caller}: the invoice XML has an unclosed #{opening}"
    end
  end

  defp refuse_other_root!(text, caller) do
    root = Regex.run(~r/<([^\s<>\/]+)([^<>]*)>/, text)

    with [_tag, name, attributes] <- root,
         {prefix, "CrossIndustryInvoice"} <- split_name(name),
         true <- declares?(attributes, prefix) do
      :ok
    else
      _other ->
        raise ArgumentError,
              "#{caller} takes a Cross Industry Invoice (UN/CEFACT CII) as UTF-8 XML: the root " <>
                "element has to be CrossIndustryInvoice in the namespace #{@invoice_namespace}" <>
                found_root(root)
    end
  end

  defp found_root([_tag, name, _attributes]), do: ", and is #{inspect(name)}"
  defp found_root(nil), do: ", and none was found"

  defp split_name(name) do
    case String.split(name, ":", parts: 2) do
      [prefix, local] -> {prefix, local}
      [local] -> {nil, local}
    end
  end

  defp declares?(attributes, prefix) do
    attribute = if prefix, do: "xmlns:" <> Regex.escape(prefix), else: "xmlns"
    attributes =~ ~r/(?:^|\s)#{attribute}\s*=\s*["']#{Regex.escape(@invoice_namespace)}["']/
  end

  @parameter "GuidelineSpecifiedDocumentContextParameter"

  defp guideline!(text, caller) do
    openings = Regex.scan(~r/<(?:[^\s<>\/:]+:)?#{@parameter}\s*>/, text, return: :index)

    with [[{at, length}]] <- openings,
         start = at + length,
         rest = binary_part(text, start, byte_size(text) - start),
         [inside, _after] <-
           Regex.split(~r/<\/(?:[^\s<>\/:]+:)?#{@parameter}\s*>/, rest, parts: 2),
         [[_element, id]] <-
           Regex.scan(~r/<(?:[^\s<>\/:]+:)?ID(?:\s[^<>]*)?>([^<]*)<\//, inside) do
      String.trim(id)
    else
      _other ->
        raise ArgumentError,
              "#{caller}: the invoice XML has to name exactly one guideline, in " <>
                "#{@parameter}/ID. It names the profile, which the document's metadata repeats."
    end
  end
end
