defmodule Tincture.PDF.Serialize do
  @moduledoc """
  Turns a `Tincture.PDF` document into PDF bytes.

  `export/1` assembles the object graph — catalog, page tree, content
  streams, resources, annotations, outlines — then writes the cross-reference
  table and trailer.

  Font embedding is a large enough concern to live on its own in
  `Tincture.PDF.FontEmbed`, which this module calls once and then treats as a
  set of object references. Image XObjects, the object table and the page
  structure are handled here.

  Text is encoded according to the font it is drawn with: literal or UTF-16BE
  for simple fonts, glyph indices for composite ones. See `Tincture.PDF.Object`
  for the string encoding rules.

  Every stream is Flate-compressed, except the XMP metadata, which stays
  readable as plain text: page content, form XObjects and widget appearances,
  font programs, ToUnicode maps, the ICC profile and attached files. Image
  data and the CIDToGIDMap carry their own filters, as before.
  `compress: false` on `Tincture.export/2` writes those streams uncompressed.
  There are no object or cross-reference streams; see the roadmap.
  """

  require Logger

  alias Tincture.Font
  alias Tincture.PDF
  alias Tincture.PDF.Appearance
  alias Tincture.PDF.Attachment
  alias Tincture.PDF.Encrypt
  alias Tincture.PDF.Facturx
  alias Tincture.PDF.FontEmbed
  alias Tincture.PDF.ICC
  alias Tincture.PDF.Object
  alias Tincture.PDF.Page
  alias Tincture.PDF.PathState
  alias Tincture.PDF.Sign
  alias Tincture.PDF.Structure
  alias Tincture.Telemetry

  @doc false
  # `compress?`: whether streams are Flate-compressed, `export/2`'s
  # `:compress`. The XMP metadata, and the streams that carry a filter of their
  # own, are written the same either way.
  @spec export(PDF.t(), boolean()) :: binary()
  def export(%PDF{} = pdf, compress? \\ true) when is_boolean(compress?) do
    metadata = %{
      page_count: length(PDF.page_numbers(pdf)),
      form_field_count: length(pdf.form_fields),
      embedded_font_count: map_size(pdf.embedded_fonts),
      image_count: map_size(pdf.images),
      encrypted?: not is_nil(pdf.encryption)
    }

    Telemetry.span([:tincture, :export], metadata, fn ->
      binary = do_export(pdf, compress?)
      {binary, %{byte_size: byte_size(binary)}}
    end)
  end

  defp do_export(%PDF{} = pdf, compress?) do
    pdf = mark_named_fonts(pdf)
    page_numbers = PDF.page_numbers(pdf)
    page_count = length(page_numbers)
    embedded_fonts_start_id = 3 + page_count * 2

    page_object_refs =
      page_numbers
      |> Enum.with_index()
      |> Map.new(fn {page_number, idx} -> {page_number, page_object_id(idx)} end)

    # Appearances come first: font embedding must see the text they draw.
    appearances = Appearance.build_all(pdf)

    {embedded_font_refs, embedded_font_objects, embedded_font_text_modes, images_start_id} =
      FontEmbed.build_embedded_font_objects_for_streams(
        pdf,
        PDF.stream_keys(pdf),
        embedded_fonts_start_id,
        [
          {:tagged_streams, true},
          {:compress, compress?},
          {:standard_fonts, true} | field_font_plan(pdf, appearances)
        ]
      )

    {image_object_refs, image_objects, form_xobjects_start_id} =
      build_image_objects(pdf.images, images_start_id)

    stream_refs = %{
      embedded_font_refs: embedded_font_refs,
      embedded_font_text_modes: embedded_font_text_modes,
      image_object_refs: image_object_refs,
      form_xobject_refs: %{},
      compress?: compress?
    }

    # Form XObjects follow the images, which their resources may name. With
    # none, every later object keeps its number.
    {form_xobject_refs, form_xobject_objects, outlines_start_id} =
      build_form_xobject_objects(pdf, stream_refs, form_xobjects_start_id)

    stream_refs = %{stream_refs | form_xobject_refs: form_xobject_refs}

    {outlines_ref, outline_objects} =
      build_outline_objects(pdf.bookmarks, page_object_refs, outlines_start_id)

    signature_start_id = outlines_start_id + length(outline_objects)

    {signature_ref, signature_objects} = build_signature_objects(pdf, signature_start_id)

    form_fields_start_id = signature_start_id + length(signature_objects)

    # The field objects are built after the /DR fonts are numbered, since their
    # appearance streams reference those fonts. How many objects a field takes
    # depends only on its type, so the numbering after them is known first.
    form_field_object_count = form_field_object_count(pdf.form_fields)
    annotations_start_id = form_fields_start_id + form_field_object_count

    {tagged_annotations, annotation_objects} =
      build_link_annotation_objects(pdf, page_object_refs, page_numbers, annotations_start_id)

    # Widgets owned by a Form element join the same table: their object
    # numbers are fixed by the field order above, and their /StructParent keys
    # continue after the links', so a document without fields keeps every key.
    tagged_annotations =
      add_widget_keys(tagged_annotations, pdf.form_fields, form_fields_start_id, page_numbers)

    structure_start_id = annotations_start_id + length(annotation_objects)

    {struct_tree_ref, structure_objects} =
      build_structure_objects(
        pdf,
        page_object_refs,
        page_numbers,
        tagged_annotations,
        structure_start_id
      )

    output_intent_start_id = structure_start_id + length(structure_objects)

    {output_intent_ref, output_intent_objects} =
      build_output_intent_objects(pdf, output_intent_start_id, compress?)

    metadata_start_id = output_intent_start_id + length(output_intent_objects)

    {metadata_ref, metadata_objects} =
      build_metadata_objects(pdf, struct_tree_ref, metadata_start_id)

    # Allocated last, after every other object but the info dictionary, so a
    # document without form fields is numbered exactly as before.
    dr_fonts_start_id = metadata_start_id + length(metadata_objects)

    {dr_font_refs, dr_font_objects} =
      build_dr_font_objects(pdf.form_fields, embedded_font_refs, dr_fonts_start_id)

    # After those, for the same reason: a document that attaches nothing keeps
    # every number.
    {attachment_refs, attachment_objects} =
      Attachment.build(
        pdf.attachments,
        dr_fonts_start_id + length(dr_font_objects),
        compress?
      )

    {form_field_refs, widget_refs, form_field_objects} =
      build_form_field_objects(
        put_struct_parents(pdf.form_fields, tagged_annotations),
        page_object_refs,
        form_fields_start_id,
        %{
          signature_field: pdf.signature && pdf.signature.field_name,
          signature_ref: signature_ref,
          appearances: appearances,
          stream_refs: stream_refs,
          dr_font_refs: Map.new(dr_font_refs)
        }
      )

    ^form_field_object_count = length(form_field_objects)
    assert_widget_numbering!(tagged_annotations, widget_refs, pdf.form_fields)

    kids =
      page_numbers
      |> Enum.with_index()
      |> Enum.map_join(" ", fn {_page_number, idx} ->
        "#{page_object_id(idx)} 0 R"
      end)

    page_objects =
      page_numbers
      |> Enum.with_index()
      |> Enum.flat_map(fn {page_number, idx} ->
        {resources, content_body} = stream_object(pdf, {:page, page_number}, stream_refs)

        annots =
          annotations_entry(
            PDF.page_annotations(pdf, page_number),
            widget_refs_for_page(widget_refs, page_number),
            page_object_refs,
            tagged_annotations
          )

        # The key into the structure parent tree. It is the page index rather
        # than an object id, so it can be written before structure objects
        # have been allocated.
        struct_parents =
          if Map.has_key?(pdf.mcid_counters, page_number), do: " /StructParents #{idx}", else: ""

        # Without this, tabbing through a page follows the order annotations
        # happen to have been added in. /S means follow the structure tree
        # instead, which is the order the document is meant to be read in -
        # the difference shows the moment a page carries both links and form
        # fields. Only emitted for a tagged document, since there is no
        # structure to follow otherwise, and emitting it always would rewrite
        # every existing document for no gain.
        tabs = if PDF.tagged?(pdf), do: " /Tabs /S", else: ""

        {page_width, page_height} = pdf |> PDF.size_of_page(page_number) |> Page.media_box()

        page_body =
          "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 #{Object.num(page_width)} #{Object.num(page_height)}]#{resources} /Contents #{content_object_id(idx)} 0 R#{annots}#{struct_parents}#{tabs} >>"

        [page_body, content_body]
      end)

    base_object_bodies = [
      catalog_object_body(
        outlines_ref,
        form_field_refs,
        pdf.form_fields,
        dr_font_refs,
        %{
          struct_tree: struct_tree_ref,
          metadata: metadata_ref,
          output_intent: output_intent_ref,
          attachments: attachment_refs
        },
        pdf
      ),
      "<< /Type /Pages /Kids [#{kids}] /Count #{page_count} >>"
      | page_objects ++
          embedded_font_objects ++
          image_objects ++
          form_xobject_objects ++
          outline_objects ++
          signature_objects ++
          form_field_objects ++
          annotation_objects ++
          structure_objects ++
          output_intent_objects ++ metadata_objects ++ dr_font_objects ++ attachment_objects
    ]

    {object_bodies, info_ref} =
      case info_object_body(pdf.metadata) do
        nil ->
          {base_object_bodies, nil}

        info_body ->
          info_id = length(base_object_bodies) + 1
          {base_object_bodies ++ [info_body], info_id}
      end

    binary = build_pdf(object_bodies, info_ref, pdf.encryption)

    case pdf.signature do
      nil -> binary
      signature -> Sign.apply_signature(binary, signature)
    end
  end

  # One page's content stream: the resource dictionary entry for the page,
  # and the stream object's body. Its resources are collected from its own
  # operations.
  defp stream_object(%PDF{} = pdf, {:page, page_number} = key, refs) do
    operations = PDF.stream_operations(pdf, key)
    {aliases, entries} = stream_resources(operations, refs)

    page_metadata = %{page_number: page_number, operation_count: length(operations)}

    # The span's :byte_size is the stream as written, compressed or not.
    {content_stream, content_length, filter} =
      Telemetry.span([:tincture, :page], page_metadata, fn ->
        {stream, filter} = Object.flate(content_stream(operations, aliases, refs), refs.compress?)
        length = IO.iodata_length(stream)
        {{stream, length, filter}, %{byte_size: length}}
      end)

    resources = resource_dictionary(entries)

    # The EOL before `endstream` is a delimiter rather than stream data, so
    # a stream whose own last byte is a newline needs one of each - or
    # /Length overstates the content by one (ISO 19005-2 clause 6.1.7.1).
    content_body =
      {:stream, "<< /Length #{content_length}#{filter} >>\nstream\n", content_stream}

    {resources, content_body}
  end

  # The resources a stream's operations need, collected by the same functions
  # for a page and for a form XObject: the aliases its operators use, and the
  # resource dictionary entries that define them.
  defp stream_resources(operations, refs) do
    {font_aliases, font_resources} =
      font_resources(operations, refs.embedded_font_refs, refs.embedded_font_text_modes)

    xobject_resources =
      xobject_resources(operations, refs.image_object_refs, refs.form_xobject_refs)

    {gs_aliases, gs_resources} = ext_gstate_resources(operations)
    {shading_aliases, shading_entries} = shading_resources(operations)

    aliases = %{fonts: font_aliases, states: gs_aliases, shadings: shading_aliases}
    {aliases, {font_resources, xobject_resources, gs_resources, shading_entries}}
  end

  # Every defined form XObject is written, placed or not, as every registered
  # image is: in definition order, one object each. A placement names it as
  # `/FmN`, N being its definition order, the way `/ImN` carries the image id.
  defp build_form_xobject_objects(%PDF{} = pdf, refs, start_object_id) do
    names = PDF.form_xobject_names(pdf)

    xobject_refs =
      names
      |> Enum.with_index(start_object_id)
      |> Map.new(fn {name, object_id} ->
        {name, {Map.fetch!(pdf.form_xobjects, name).id, object_id}}
      end)

    objects = Enum.map(names, &form_xobject_object(pdf, &1, refs))
    {xobject_refs, objects, start_object_id + length(names)}
  end

  # Written by `form_xobject/2`, the writer every widget appearance uses, with
  # its content and resources produced from operations as a page's are. No
  # telemetry span is emitted for it.
  defp form_xobject_object(%PDF{} = pdf, name, refs) do
    xobject = Map.fetch!(pdf.form_xobjects, name)

    form_xobject(
      {0, 0, xobject.width, xobject.height},
      xobject_stream(xobject.operations, refs),
      refs.compress?
    )
  end

  # A public form XObject's content and resources: the page's resource
  # collectors name its fonts, images and states as they would on a page.
  defp xobject_stream(operations, refs) do
    {aliases, entries} = stream_resources(operations, refs)
    {content_stream(operations, aliases, refs), resource_entries(entries)}
  end

  defp build_signature_objects(%PDF{signature: nil}, _start_id), do: {nil, []}

  defp build_signature_objects(%PDF{signature: signature}, start_id) do
    {start_id, [Sign.placeholder_dictionary(signature)]}
  end

  defp page_object_id(index), do: 3 + index * 2
  defp content_object_id(index), do: page_object_id(index) + 1

  defp catalog_object_body(
         outlines_ref,
         form_field_refs,
         form_fields,
         dr_font_refs,
         refs,
         pdf
       ) do
    outlines =
      case outlines_ref do
        nil -> ""
        id -> " /Outlines #{id} 0 R /PageMode /UseOutlines"
      end

    # /MarkInfo is what declares the document tagged; without it a reader is
    # entitled to ignore the structure tree entirely.
    structure =
      case refs.struct_tree do
        nil -> ""
        id -> " /StructTreeRoot #{id} 0 R /MarkInfo << /Marked true >>"
      end

    language =
      case pdf.language do
        nil -> ""
        lang -> " /Lang #{Object.format_text(lang)}"
      end

    metadata =
      case refs.metadata do
        nil -> ""
        id -> " /Metadata #{id} 0 R"
      end

    # A reader showing the file name instead of the document title is a
    # failure for anyone navigating by title, so a tagged document says which
    # to prefer.
    viewer_preferences =
      if refs.struct_tree, do: " /ViewerPreferences << /DisplayDocTitle true >>", else: ""

    # PDF/A forbids device colour with no stated meaning: without an output
    # intent, `1 0 0 rg` means "as red as this device gets", which is not
    # reproducible in a decade's time.
    output_intent =
      case refs.output_intent do
        nil ->
          ""

        id ->
          " /OutputIntents [<< /Type /OutputIntent /S /GTS_PDFA1" <>
            " /OutputConditionIdentifier " <>
            Object.format_text(ICC.output_condition_identifier()) <>
            " /Info " <>
            Object.format_text(ICC.output_condition_identifier()) <>
            " /DestOutputProfile #{id} 0 R >>]"
      end

    "<< /Type /Catalog /Pages 2 0 R#{outlines}" <>
      "#{acro_form_entry(form_field_refs, form_fields, dr_font_refs, pdf.pdf_a)}" <>
      "#{structure}#{language}" <>
      "#{metadata}#{viewer_preferences}#{output_intent}" <>
      "#{Attachment.catalog_entries(refs.attachments)} >>"
  end

  defp build_output_intent_objects(%PDF{pdf_a: nil}, _start_id, _compress?), do: {nil, []}

  defp build_output_intent_objects(%PDF{}, start_id, compress?) do
    {profile, filter} = Object.flate(ICC.srgb(), compress?)
    length = IO.iodata_length(profile)

    object =
      {:stream, "<< /N #{ICC.components()} /Length #{length}#{filter} >>\nstream\n", profile}

    {start_id, [object]}
  end

  # XMP is the metadata format the archival and accessibility standards
  # require; the info dictionary alone does not satisfy either. Emitted only
  # when there is something to say.
  defp build_metadata_objects(%PDF{} = pdf, struct_tree_ref, start_id) do
    case xmp_packet(pdf, struct_tree_ref) do
      nil -> {nil, []}
      packet -> {start_id, [xmp_object_body(packet)]}
    end
  end

  # Never compressed: metadata "is visible as plain text to tools that are not
  # PDF-aware only if the metadata stream is both unfiltered and unencrypted"
  # (ISO 32000-1 14.3.2, NOTE 2), and /EncryptMetadata false keeps it
  # unencrypted.
  defp xmp_object_body(packet) do
    {:stream, "<< /Type /Metadata /Subtype /XML /Length #{byte_size(packet)} >>\nstream\n",
     packet}
  end

  @pdf_ua_schema %{
    namespace: "http://www.aiim.org/pdfua/ns/id/",
    prefix: "pdfuaid",
    name: "PDF/UA identification schema",
    properties: [{"part", "Integer", "internal", "Part of ISO 14289 standard"}]
  }

  defp xmp_packet(%PDF{metadata: metadata} = pdf, struct_tree_ref) do
    invoice = Facturx.find(pdf)

    if map_size(metadata) == 0 and is_nil(struct_tree_ref) and is_nil(pdf.language) and
         is_nil(pdf.pdf_a) and is_nil(invoice) do
      nil
    else
      # Claimed only for a tagged document: asserting PDF/UA on an untagged
      # file would be a false claim baked into the bytes.
      ua_id =
        if struct_tree_ref do
          ~s(    <rdf:Description rdf:about="" xmlns:pdfuaid="http://www.aiim.org/pdfua/ns/id/">\n) <>
            "      <pdfuaid:part>1</pdfuaid:part>\n    </rdf:Description>\n"
        else
          ""
        end

      """
      <?xpacket begin="\uFEFF" id="W5M0MpCehiHzreSzNTczkc9d"?>
      <x:xmpmeta xmlns:x="adobe:ns:meta/">
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      #{pdf_a_identification(pdf.pdf_a)}\
      #{ua_id}\
      #{extension_schemas(struct_tree_ref, pdf.pdf_a, invoice)}\
      #{Facturx.xmp_properties(invoice)}\
      #{dublin_core_description(metadata, pdf.language)}\
      #{pdf_description(metadata)}\
        </rdf:RDF>
      </x:xmpmeta>
      <?xpacket end="w"?>
      """
    end
  end

  defp pdf_a_identification(nil), do: ""

  defp pdf_a_identification({part, conformance}) do
    ~s(    <rdf:Description rdf:about="" xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/">\n) <>
      "      <pdfaid:part>#{part}</pdfaid:part>\n" <>
      "      <pdfaid:conformance>#{conformance |> Atom.to_string() |> String.upcase()}" <>
      "</pdfaid:conformance>\n    </rdf:Description>\n"
  end

  # PDF/A permits only predefined XMP schemas unless the file describes the
  # others itself. pdfuaid is not among the predefined set, so a document
  # claiming both PDF/A and PDF/UA must carry this description of it -
  # otherwise the very property asserting accessibility invalidates the
  # archival claim. The Factur-X properties need one for the same reason.
  # There is one pdfaExtension:schemas bag, however many schemas it holds.
  defp extension_schemas(struct_tree_ref, pdf_a, invoice) do
    ua = if struct_tree_ref && pdf_a, do: [@pdf_ua_schema], else: []
    facturx = if invoice, do: [Facturx.extension_schema()], else: []

    case ua ++ facturx do
      [] ->
        ""

      schemas ->
        """
            <rdf:Description rdf:about=""
                xmlns:pdfaExtension="http://www.aiim.org/pdfa/ns/extension/"
                xmlns:pdfaSchema="http://www.aiim.org/pdfa/ns/schema#"
                xmlns:pdfaProperty="http://www.aiim.org/pdfa/ns/property#">
              <pdfaExtension:schemas>
                <rdf:Bag>
        #{Enum.map_join(schemas, &extension_schema/1)}\
                </rdf:Bag>
              </pdfaExtension:schemas>
            </rdf:Description>
        """
    end
  end

  defp extension_schema(schema) do
    """
              <rdf:li rdf:parseType="Resource">
                <pdfaSchema:namespaceURI>#{schema.namespace}</pdfaSchema:namespaceURI>
                <pdfaSchema:prefix>#{schema.prefix}</pdfaSchema:prefix>
                <pdfaSchema:schema>#{schema.name}</pdfaSchema:schema>
                <pdfaSchema:property>
                  <rdf:Seq>
    #{Enum.map_join(schema.properties, &extension_property/1)}\
                  </rdf:Seq>
                </pdfaSchema:property>
              </rdf:li>
    """
  end

  defp extension_property({name, type, category, description}) do
    """
                    <rdf:li rdf:parseType="Resource">
                      <pdfaProperty:category>#{category}</pdfaProperty:category>
                      <pdfaProperty:description>#{description}</pdfaProperty:description>
                      <pdfaProperty:name>#{name}</pdfaProperty:name>
                      <pdfaProperty:valueType>#{type}</pdfaProperty:valueType>
                    </rdf:li>
    """
  end

  defp dublin_core_description(metadata, language) do
    title = xmp_language_alternative("dc:title", Map.get(metadata, :title), language)

    description =
      xmp_language_alternative("dc:description", Map.get(metadata, :subject), language)

    creator = xmp_sequence("dc:creator", Map.get(metadata, :author))

    case title <> description <> creator do
      "" ->
        ""

      body ->
        ~s(    <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">\n) <>
          body <> "    </rdf:Description>\n"
    end
  end

  defp pdf_description(metadata) do
    keywords = xmp_simple("pdf:Keywords", Map.get(metadata, :keywords))
    producer = xmp_simple("pdf:Producer", Map.get(metadata, :creator) || "Tincture")

    case keywords <> producer do
      "" ->
        ""

      body ->
        ~s(    <rdf:Description rdf:about="" xmlns:pdf="http://ns.adobe.com/pdf/1.3/">\n) <>
          body <> "    </rdf:Description>\n"
    end
  end

  defp xmp_simple(_tag, nil), do: ""
  defp xmp_simple(tag, value), do: "      <#{tag}>#{xmp_escape(value)}</#{tag}>\n"

  defp xmp_sequence(_tag, nil), do: ""

  defp xmp_sequence(tag, value) do
    "      <#{tag}><rdf:Seq><rdf:li>#{xmp_escape(value)}</rdf:li></rdf:Seq></#{tag}>\n"
  end

  defp xmp_language_alternative(_tag, nil, _language), do: ""

  defp xmp_language_alternative(tag, value, language) do
    lang = language || "x-default"

    "      <#{tag}><rdf:Alt><rdf:li xml:lang=\"#{lang}\">#{xmp_escape(value)}" <>
      "</rdf:li></rdf:Alt></#{tag}>\n"
  end

  defp xmp_escape(value) do
    value
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp build_structure_objects(%PDF{structure_tree: []}, _refs, _pages, _tagged, _start_id),
    do: {nil, []}

  defp build_structure_objects(pdf, page_object_refs, page_numbers, tagged, start_id) do
    root_id = start_id
    parent_tree_id = start_id + 1

    # The ID tree is emitted only when something is registered in it, so a
    # document with no Note elements serialises exactly as it did before.
    registers? = pdf.structure_tree |> Structure.flatten() |> Enum.any?(&registers_id?/1)
    id_tree_id = if registers?, do: start_id + 2, else: nil
    first_element_id = if id_tree_id, do: start_id + 3, else: start_id + 2

    {numbered, _next_id} = number_elements(pdf.structure_tree, nil, first_element_id)
    element_ids = structure_element_ids(numbered)

    element_objects =
      Enum.map(numbered, fn entry ->
        structure_element_body(entry, root_id, page_object_refs, tagged, element_ids)
      end)

    root_kids =
      numbered
      |> Enum.filter(&is_nil(&1.parent))
      |> Enum.map_join(" ", fn entry -> "#{entry.id} 0 R" end)

    id_tree_entry = if id_tree_id, do: " /IDTree #{id_tree_id} 0 R", else: ""

    root =
      "<< /Type /StructTreeRoot /K [#{root_kids}] /ParentTree #{parent_tree_id} 0 R" <>
        id_tree_entry <>
        " /ParentTreeNextKey #{length(page_numbers) + map_size(tagged)} >>"

    id_tree_objects = if id_tree_id, do: [id_tree_body(element_ids)], else: []

    {root_id,
     [root, parent_tree_body(numbered, page_numbers, tagged)] ++
       id_tree_objects ++ element_objects}
  end

  # Each element with the object number it is written as, its parent's entry
  # and its kids' numbers: depth-first, parents first, so an element's number
  # is lower than its children's. Numbered by position in the tree, not looked
  # up by value: two elements can be equal as terms - two empty :section
  # scopes on one page - and a lookup by value would give both one object,
  # listed twice in its parent's /K, and leave the other unreachable.
  defp number_elements(elements, parent, next_id) do
    Enum.flat_map_reduce(elements, next_id, fn element, id ->
      entry = %{element: element, id: id, parent: parent, kid_ids: []}
      {kids, after_kids} = number_elements(element.kids, entry, id + 1)
      kid_ids = for %{parent: %{id: ^id}} = kid <- kids, do: kid.id
      {[%{entry | kid_ids: kid_ids} | kids], after_kids}
    end)
  end

  defp structure_id_entry(%{id: object_id}, element_ids) do
    case Map.fetch(element_ids, object_id) do
      {:ok, id} -> " /ID #{Object.format_text(id)}"
      :error -> ""
    end
  end

  # A structure element's /ID is a key into /IDTree, the name tree on
  # /StructTreeRoot that ISO 32000-1 makes the mechanism for dereferencing it.
  # An /ID with no tree to resolve it through is not merely unverified, it is
  # unusable - and no veraPDF profile carries a rule about the tree at all, so
  # nothing would have said so. Clause 7.9's two rules look only at the element:
  # that an /ID is present, and that it is unique.
  #
  # The mechanism is general - any structure element may carry an /ID - and is
  # applied narrowly. Only Note elements register one, because nothing in
  # Tincture emits a reference to a structure element by ID, and an /ID on every
  # element would grow every tagged document to no purpose. Extending it later
  # is a call site, not a redesign.
  defp registers_id?(%{tag: :note}), do: true
  defp registers_id?(_element), do: false

  # Keyed by object number, the element's identity in the file.
  defp structure_element_ids(numbered) do
    registered = Enum.filter(numbered, &registers_id?(&1.element))

    # /Names is ordered by byte comparison, not numerically, so "note10" sorts
    # between "note1" and "note2". Zero-padding to a fixed width makes the two
    # orders agree, and the array is sorted by the string as well, so neither
    # is load-bearing alone. A misordered name tree fails silently: most
    # viewers scan linearly and find the key regardless.
    width = registered |> length() |> Integer.digits() |> length() |> max(4)

    {pairs, _next} =
      Enum.map_reduce(registered, 1, fn %{element: element, id: object_id}, counter ->
        case element[:id] do
          nil ->
            generated = "note" <> String.pad_leading(Integer.to_string(counter), width, "0")
            {{object_id, generated}, counter + 1}

          explicit ->
            {{object_id, explicit}, counter}
        end
      end)

    element_ids = Map.new(pairs)
    assert_unique_ids!(element_ids)
    element_ids
  end

  # ISO 14289-1 clause 7.9 test 2: each Note shall have a unique ID. Only an
  # explicit :id can collide, since generated ones count upwards.
  defp assert_unique_ids!(element_ids) do
    values = Map.values(element_ids)

    case values -- Enum.uniq(values) do
      [] ->
        :ok

      duplicates ->
        raise ArgumentError,
              "structure element ids must be unique within a document, repeated: " <>
                inspect(Enum.uniq(duplicates))
    end
  end

  defp id_tree_body(element_ids) do
    names =
      element_ids
      |> Enum.map(fn {object_id, id} -> {id, object_id} end)
      |> Enum.sort_by(fn {id, _object_id} -> id end)
      |> Enum.map_join(" ", fn {id, object_id} ->
        "#{Object.format_text(id)} #{object_id} 0 R"
      end)

    "<< /Names [#{names}] >>"
  end

  # One number tree, two kinds of entry. A page's /StructParents key maps to an
  # array indexed by MCID, so a reader that finds marked content can get back to
  # the element owning it. An annotation's /StructParent key maps straight to
  # its element, since an annotation is one object rather than a sequence.
  defp parent_tree_body(numbered, page_numbers, tagged) do
    pieces =
      for %{element: element, id: id} <- numbered,
          {page_number, mcid} <- Structure.content(element),
          do: {page_number, mcid, id}

    by_page = Enum.group_by(pieces, &elem(&1, 0))

    page_entries =
      page_numbers
      |> Enum.with_index()
      |> Enum.filter(fn {page_number, _idx} -> Map.has_key?(by_page, page_number) end)
      |> Enum.map(fn {page_number, idx} ->
        refs =
          by_page
          |> Map.fetch!(page_number)
          |> Enum.sort_by(fn {_page_number, mcid, _id} -> mcid end)
          |> Enum.map_join(" ", fn {_page_number, _mcid, id} -> "#{id} 0 R" end)

        {idx, "[#{refs}]"}
      end)

    annotation_entries =
      for entry <- numbered,
          annotation_id <- Map.get(entry.element, :annotation_ids, []),
          {_object_id, key} = Map.fetch!(tagged, annotation_id) do
        {key, "#{entry.id} 0 R"}
      end

    # /Nums has to be ascending by key: it is a number tree, and a reader is
    # entitled to binary-search it.
    nums =
      (page_entries ++ annotation_entries)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join(" ", fn {key, value} -> "#{key} #{value}" end)

    "<< /Nums [#{nums}] >>"
  end

  defp structure_element_body(entry, root_id, page_object_refs, tagged, element_ids) do
    %{element: element, kid_ids: kid_ids} = entry
    parent = entry.parent && entry.parent.element
    parent_id = if entry.parent, do: entry.parent.id, else: root_id

    page_ref = Map.fetch!(page_object_refs, element.page_number)

    # /OBJR is how a structure element owns an annotation rather than content:
    # it says "my child is that object", which is what makes a link reachable
    # from the structure tree at all.
    object_refs =
      Enum.map(Map.get(element, :annotation_ids, []), fn annotation_id ->
        {object_id, _key} = Map.fetch!(tagged, annotation_id)
        "<< /Type /OBJR /Obj #{object_id} 0 R >>"
      end)

    # Content on the page that /Pg names is its number. Content on another page
    # says which.
    content =
      for {page_number, mcid} <- Structure.content(element) do
        if page_number == element.page_number,
          do: Integer.to_string(mcid),
          else: "<< /Type /MCR /Pg #{page_object_refs[page_number]} 0 R /MCID #{mcid} >>"
      end

    kids =
      content ++
        Enum.map(kid_ids, fn kid_id -> "#{kid_id} 0 R" end) ++
        object_refs

    kids_entry = if kids == [], do: "", else: " /K [#{Enum.join(kids, " ")}]"

    "<< /Type /StructElem /S /#{Structure.tag_name(element.tag)}" <>
      " /P #{parent_id} 0 R /Pg #{page_ref} 0 R" <>
      kids_entry <>
      structure_id_entry(entry, element_ids) <>
      structure_text_entry(" /Alt ", element[:alt]) <>
      structure_text_entry(" /ActualText ", element[:actual_text]) <>
      structure_text_entry(" /T ", element[:title]) <>
      structure_text_entry(" /Lang ", element[:lang]) <>
      attributes_entry(element, parent) <> " >>"
  end

  defp structure_text_entry(_key, nil), do: ""
  defp structure_text_entry(key, value), do: key <> Object.format_text(value)

  # /A holds one attribute dictionary per owner, or an array of them. An
  # element with no attributes gets no /A at all, never an empty dictionary.
  defp attributes_entry(element, parent) do
    case Enum.reject(
           [scope_attributes(element[:scope]), layout_attributes(element, parent)],
           &is_nil/1
         ) do
      [] -> ""
      [attributes] -> " /A #{attributes}"
      several -> " /A [#{Enum.join(several, " ")}]"
    end
  end

  # Table attributes live in an attribute dictionary owned by /Table, not as
  # direct keys on the element. A bare /Scope is ignored, which leaves the
  # table's structure undeterminable and fails ISO 14289-1 clause 7.5.
  defp scope_attributes(nil), do: nil
  defp scope_attributes(:row), do: "<< /O /Table /Scope /Row >>"
  defp scope_attributes(:column), do: "<< /O /Table /Scope /Column >>"
  defp scope_attributes(:both), do: "<< /O /Table /Scope /Both >>"

  # Layout attributes (ISO 32000-1 §14.8.5.4). An inline-level element sitting
  # directly in a grouping element is laid out as a block, and /Placement /Block
  # says so - "when applied to an ILSE, any value except Inline shall cause the
  # element to be treated as a BLSE" (Table 343). A figure carries the /BBox
  # Table 344 requires of one that appears in its entirety on a single page.
  defp layout_attributes(element, parent) do
    entries =
      [placement_entry(element, parent), bbox_entry(element[:bbox])]
      |> Enum.reject(&is_nil/1)

    if entries == [], do: nil, else: "<< /O /Layout #{Enum.join(entries, " ")} >>"
  end

  defp placement_entry(%{tag: tag}, %{tag: parent_tag}) do
    if Structure.inline_level?(tag) and Structure.grouping?(parent_tag),
      do: "/Placement /Block"
  end

  defp placement_entry(_element, nil), do: nil

  defp bbox_entry(nil), do: nil

  defp bbox_entry({left, bottom, right, top}),
    do: "/BBox [#{Enum.map_join([left, bottom, right, top], " ", &Object.num/1)}]"

  # In a document that declares PDF/A, a field names a font in /DA, and that
  # font enters /DR, only if its appearance draws text with it: a text or
  # choice field, or a push button or signature field with a :label. A
  # checkbox, a radio group and an unlabelled signature name none, so the
  # document never names a font it does not embed: a viewer that redraws a
  # field draws with its /DA font. Outside PDF/A every field writes /DA, as
  # before.
  defp mark_named_fonts(%PDF{pdf_a: nil} = pdf), do: pdf

  defp mark_named_fonts(%PDF{} = pdf) do
    %PDF{pdf | form_fields: Enum.map(pdf.form_fields, &Map.put(&1, :names_font, draws_text?(&1)))}
  end

  defp draws_text?(%{type: type}) when type in [:text, :choice], do: true
  defp draws_text?(field), do: Map.has_key?(field, :label)

  defp names_font?(field), do: Map.get(field, :names_font, true)

  defp default_appearance_key(field) do
    if names_font?(field),
      do: " /DA #{Object.format_text(field_appearance_string(field))}",
      else: ""
  end

  defp acro_form_entry([], _form_fields, _dr_font_refs, _pdf_a), do: ""

  defp acro_form_entry(form_field_refs, form_fields, dr_font_refs, pdf_a) do
    fields = Enum.map_join(form_field_refs, " ", fn id -> "#{id} 0 R" end)

    # Every text and choice field carries its own appearance stream, and
    # button-like fields always have, so /NeedAppearances is never written:
    # a field displays the same everywhere, including where no viewer
    # regenerates it - printing, thumbnails, server-side rasterising. PDF/A
    # requires the flag absent or false (ISO 19005-2 clause 6.4.1).
    #
    # /DR is the resource dictionary the /DA strings resolve font names
    # against, and from which a viewer builds a new appearance when someone
    # edits a field.

    # /SigFlags 3 is SignaturesExist and AppendOnly: it tells a reader the form
    # contains a signature and must only ever be changed by appending, since
    # rewriting the file would break the byte range the signature covers.
    signature_flags =
      if Enum.any?(form_fields, &(&1.type == :signature)), do: " /SigFlags 3", else: ""

    " /AcroForm << /Fields [#{fields}]#{signature_flags}" <>
      default_appearance_entry(form_fields, pdf_a) <>
      default_resources_entry(dr_font_refs) <> " >>"
  end

  # The document-level default appearance. Its font must be one /DR holds
  # (ISO 32000-1 12.7.3.3), and /DR holds only the fields' own fonts, so it is
  # written only when some field uses Helvetica. Every widget carries its own
  # /DA, so leaving it out loses nothing; the key is optional. A document
  # that declares PDF/A writes none: every field that draws text names its
  # own font, so nothing is left to default.
  defp default_appearance_entry(form_fields, nil) do
    if Enum.any?(form_fields, &(&1.font == "Helvetica")),
      do: " /DA #{Object.format_text("/Helv 0 Tf 0 g")}",
      else: ""
  end

  defp default_appearance_entry(_form_fields, _pdf_a), do: ""

  # /DR is optional (ISO 32000-1 Table 218). It is empty only in a document
  # that declares PDF/A whose fields draw no text, and is then left out.
  defp default_resources_entry([]), do: ""

  defp default_resources_entry(dr_font_refs),
    do: " /DR << /Font << #{acro_form_font_resources(dr_font_refs)} >> >>"

  # Every /DR font is an object of its own, which /DR references. ISO 32000-1
  # 7.3.10 allows the dictionary inline as well - "the semantics are
  # equivalent" - but Acrobat Reader draws no value for a field whose /DA font
  # is inline in /DR: the value shows only while the field has focus.
  #
  # A standard font gets one new object, with WinAnsi. An embedded font is a
  # reference to the very Type0 dictionary page text uses: one dictionary, one
  # program.
  defp build_dr_font_objects(form_fields, embedded_font_refs, start_id) do
    fonts = form_fields |> Enum.filter(&names_font?/1) |> Enum.map(& &1.font) |> Enum.uniq()
    standard_fonts = Enum.reject(fonts, &Map.has_key?(embedded_font_refs, &1))
    standard_refs = Map.new(Enum.with_index(standard_fonts, start_id))

    objects =
      Enum.map(standard_fonts, fn font_name ->
        "<< /Type /Font /Subtype /Type1 " <>
          "/BaseFont /#{Object.sanitize_name(font_name)} /Encoding /WinAnsiEncoding >>"
      end)

    refs =
      Enum.map(fonts, fn font_name ->
        {font_name,
         Map.get_lazy(embedded_font_refs, font_name, fn -> standard_refs[font_name] end)}
      end)

    {refs, objects}
  end

  defp acro_form_font_resources(dr_font_refs) do
    Enum.map_join(dr_font_refs, " ", fn {font_name, id} ->
      "#{acro_form_font_alias(font_name)} #{id} 0 R"
    end)
  end

  # What font embedding has to know about the fields: the text each embedded
  # field font must draw; that every such font is Type0, since /DA names it;
  # and, for editable fields, that the font is whole and covers its whole
  # cmap. The text is each field's appearance stream, exactly what it draws -
  # a text or choice value, a push button's caption, a signature's label -
  # plus, for a choice field, every option as an operation list keyed
  # {:field, name} that is never written: a viewer draws whichever option
  # someone picks. A standard-14 field contributes nothing.
  defp field_font_plan(%PDF{} = pdf, appearances) do
    fields =
      Enum.filter(pdf.form_fields, fn field ->
        field.type in [:text, :choice, :push_button, :signature] and
          Map.has_key?(pdf.embedded_fonts, field.font)
      end)

    editable = Enum.filter(fields, &PDF.editable_field?/1)

    whole =
      for field <- fields,
          Map.get(field, :full_font) == true or PDF.editable_field?(field),
          into: MapSet.new(),
          do: field.font

    # An invisible signature field has no appearance, and draws nothing.
    drawn =
      for field <- fields, appearance = Map.get(appearances, field.name), appearance != nil do
        {appearance.key, appearance.content}
      end

    options = for %{type: :choice} = field <- fields, do: field_options_stream(field)

    [
      extra_streams: drawn ++ options,
      type0: MapSet.new(fields, & &1.font),
      whole: whole,
      whole_cmap: MapSet.new(editable, & &1.font)
    ]
  end

  defp field_options_stream(field) do
    font = {field.font, field.size}
    {{:field, field.name}, Enum.map(field.options, &{:text_at, 0, 0, &1, font})}
  end

  # /Helv is the conventional alias for Helvetica in an AcroForm resource
  # dictionary; anything else gets a name derived from the font.
  defp acro_form_font_alias("Helvetica"), do: "/Helv"
  defp acro_form_font_alias(font_name), do: "/" <> Object.sanitize_name(font_name)

  defp build_outline_objects([], _page_object_refs, _start_id), do: {nil, []}

  defp build_outline_objects(bookmarks, page_object_refs, start_id) do
    count = length(bookmarks)
    root_id = start_id
    item_ids = Enum.to_list((start_id + 1)..(start_id + count))
    first_item_id = hd(item_ids)
    last_item_id = List.last(item_ids)

    root_object =
      "<< /Type /Outlines /First #{first_item_id} 0 R /Last #{last_item_id} 0 R /Count #{count} >>"

    item_objects =
      bookmarks
      |> Enum.with_index()
      |> Enum.map(fn {bookmark, idx} ->
        item_id = Enum.at(item_ids, idx)
        prev_ref = if idx > 0, do: " /Prev #{Enum.at(item_ids, idx - 1)} 0 R", else: ""
        next_ref = if idx + 1 < count, do: " /Next #{Enum.at(item_ids, idx + 1)} 0 R", else: ""
        page_object_id = page_object_refs |> Map.fetch!(bookmark.page_number)
        title = Object.format_text(bookmark.title)

        {
          item_id,
          "<< /Title #{title} /Parent #{root_id} 0 R#{prev_ref}#{next_ref} /Dest [#{page_object_id} 0 R /Fit] >>"
        }
      end)
      |> Enum.sort_by(fn {item_id, _body} -> item_id end)
      |> Enum.map(fn {_item_id, body} -> body end)

    {root_id, [root_object | item_objects]}
  end

  defp build_image_objects(images, start_object_id) do
    image_ids = images |> Map.keys() |> Enum.sort()

    {refs, objects_reversed, next_object_id} =
      Enum.reduce(image_ids, {%{}, [], start_object_id}, fn image_id,
                                                            {acc_refs, acc_objects, next_id} ->
        image = Map.fetch!(images, image_id)

        case Map.get(image, :alpha_data) do
          nil ->
            refs = Map.put(acc_refs, image_id, %{main: next_id})
            object = image_object_body(image, nil)
            {refs, [object | acc_objects], next_id + 1}

          _alpha_data ->
            refs = Map.put(acc_refs, image_id, %{main: next_id, smask: next_id + 1})
            smask_id = next_id + 1
            main_object = image_object_body(image, smask_id)
            alpha_object = alpha_image_object_body(image)
            {refs, [alpha_object, main_object | acc_objects], next_id + 2}
        end
      end)

    {refs, Enum.reverse(objects_reversed), next_object_id}
  end

  defp info_object_body(metadata) when map_size(metadata) == 0, do: nil

  defp info_object_body(metadata) when is_map(metadata) do
    fields =
      [
        {:title, "Title"},
        {:author, "Author"},
        {:subject, "Subject"},
        {:keywords, "Keywords"},
        {:creator, "Creator"}
      ]
      |> Enum.flat_map(fn {key, label} ->
        case Map.get(metadata, key) do
          nil -> []
          value when is_binary(value) -> ["/#{label} #{Object.format_text(value)}"]
        end
      end)

    case fields do
      [] -> nil
      _ -> "<< #{Enum.join(fields, " ")} >>"
    end
  end

  defp build_pdf(object_bodies, info_ref, encryption) do
    header = "%PDF-1.4\n%\xE2\xE3\xCF\xD3\n"

    # The /Encrypt dictionary is appended last and is itself never encrypted -
    # a reader has to read it before it holds any key.
    {object_bodies, encrypt_ref} =
      case encryption do
        nil ->
          {object_bodies, nil}

        context ->
          {object_bodies ++ [Encrypt.encrypt_dictionary(context)], length(object_bodies) + 1}
      end

    {objects_reversed, offsets_reversed, cursor} =
      Enum.reduce(Enum.with_index(object_bodies, 1), {[], [], byte_size(header)}, fn {body, id},
                                                                                     {acc_objects,
                                                                                      acc_offsets,
                                                                                      acc_cursor} ->
        body = maybe_encrypt_object(body, id, encrypt_ref, encryption)
        object = [Integer.to_string(id), " 0 obj\n", body, "\nendobj\n"]
        next_cursor = acc_cursor + IO.iodata_length(object)
        {[object | acc_objects], [acc_cursor | acc_offsets], next_cursor}
      end)

    objects = Enum.reverse(objects_reversed)
    offsets = Enum.reverse(offsets_reversed)
    xref_offset = cursor
    object_count = length(object_bodies)

    xref =
      ["xref\n0 #{object_count + 1}\n", "0000000000 65535 f \n"] ++
        Enum.map(offsets, fn offset ->
          :io_lib.format("~10..0B 00000 n \n", [offset])
        end)

    info_part =
      case info_ref do
        nil -> ""
        id -> " /Info #{id} 0 R"
      end

    encrypt_part =
      case encrypt_ref do
        nil -> ""
        id -> " /Encrypt #{id} 0 R"
      end

    # /ID is required for every document by PDF/A, not only encrypted ones.
    # Both halves are the same for a file that has never been incrementally
    # updated. Derived from the object bytes rather than the clock, so building
    # the same document twice produces the same file.
    id_part =
      case encryption do
        nil ->
          hex = objects |> :erlang.md5() |> Base.encode16(case: :upper)
          " /ID [<#{hex}> <#{hex}>]"

        context ->
          hex = Base.encode16(Encrypt.id(context), case: :upper)
          " /ID [<#{hex}> <#{hex}>]"
      end

    trailer = [
      "trailer\n<< /Size #{object_count + 1} /Root 1 0 R#{info_part}#{encrypt_part}#{id_part} >>\n",
      "startxref\n#{xref_offset}\n",
      "%%EOF\n"
    ]

    IO.iodata_to_binary([header, objects, xref, trailer])
  end

  defp maybe_encrypt_object(body, _id, _encrypt_ref, nil), do: stream_iodata(body)
  defp maybe_encrypt_object(body, id, id, _encryption), do: stream_iodata(body)

  # Whether a body is a stream is what its writer said, {:stream, head, data},
  # not something read off its shape: an image's or a form XObject's
  # dictionary is built from more parts than a page's, and was once taken
  # for a dictionary with strings in it. A stream goes to encrypt_object/2 in
  # the [dictionary, data, "endstream"] form it encrypts as a stream; every
  # other body has only its strings encrypted.
  defp maybe_encrypt_object({:stream, head, data}, _id, _encrypt_ref, context),
    do: Encrypt.encrypt_object([head, data, "\nendstream"], context)

  defp maybe_encrypt_object(body, _id, _encrypt_ref, context),
    do: body |> IO.iodata_to_binary() |> Encrypt.encrypt_strings(context)

  # A stream as written: its dictionary, ending in the `stream` keyword and
  # its EOL, the data, and the EOL that delimits `endstream`.
  defp stream_iodata({:stream, head, data}), do: [head, data, "\nendstream"]
  defp stream_iodata(body), do: body

  # The resource collectors each take one content stream's operations, and
  # give the resources that stream needs. They are public, undocumented, so
  # that each can be tested on a hand-built operations list.

  @doc false
  @spec font_resources([PDF.op()], %{optional(String.t()) => pos_integer()}) ::
          {%{optional(String.t()) => String.t()}, String.t()}
  @spec font_resources([PDF.op()], %{optional(String.t()) => pos_integer()}, map()) ::
          {%{optional(String.t()) => String.t()}, String.t()}
  def font_resources(operations, embedded_font_refs, text_modes \\ %{}) do
    fonts = FontEmbed.font_names_from_operations(operations)

    aliases =
      fonts
      |> Enum.with_index(1)
      |> Map.new(fn {font_name, index} ->
        {font_name, "F#{index}"}
      end)

    resources =
      fonts
      |> Enum.with_index(1)
      |> Enum.map_join(" ", fn {font_name, index} ->
        case Map.get(embedded_font_refs, font_name) do
          nil ->
            encoding =
              if text_modes[font_name] == :win_ansi_page,
                do: " /Encoding /WinAnsiEncoding",
                else: ""

            "/F#{index} << /Type /Font /Subtype /Type1 /BaseFont /#{font_name}#{encoding} >>"

          object_id ->
            "/F#{index} #{object_id} 0 R"
        end
      end)

    {aliases, resources}
  end

  @doc false
  @spec xobject_resources([PDF.op()], %{optional(pos_integer()) => map()}) :: String.t()
  def xobject_resources(operations, image_object_ids),
    do: xobject_resources(operations, image_object_ids, %{})

  # Images first, then form XObjects, each in first-use order.
  @doc false
  @spec xobject_resources(
          [PDF.op()],
          %{optional(pos_integer()) => map()},
          %{optional(PDF.xobject_name()) => {pos_integer(), pos_integer()}}
        ) :: String.t()
  def xobject_resources(operations, image_object_ids, form_xobject_refs) do
    images =
      operations
      |> Enum.flat_map(fn
        {:image, _x, _y, _width, _height, image_id} -> [image_id]
        _ -> []
      end)
      |> Enum.uniq()
      |> Enum.map(fn image_id ->
        object_id = image_object_ids |> Map.fetch!(image_id) |> Map.fetch!(:main)
        "/Im#{image_id} #{object_id} 0 R"
      end)

    forms =
      operations
      |> Enum.flat_map(fn
        {:form_xobject, name, _x, _y, _scale_x, _scale_y} -> [name]
        _ -> []
      end)
      |> Enum.uniq()
      |> Enum.map(fn name ->
        {number, object_id} = Map.fetch!(form_xobject_refs, name)
        "/Fm#{number} #{object_id} 0 R"
      end)

    Enum.join(images ++ forms, " ")
  end

  # Annotation dictionaries are emitted directly inside the page's /Annots
  # array rather than as indirect objects. The specification permits either,
  # and keeping them direct means adding a link does not renumber every object
  # that follows it.
  defp annotations_entry([], [], _page_object_refs, _tagged), do: ""

  defp annotations_entry(annotations, widget_refs, page_object_refs, tagged) do
    # A tagged link has to be indirect: its structure element points at it
    # through /OBJR, and an inline dictionary has no object number to point at.
    # Form widgets are indirect for a related reason - the catalog's /AcroForm
    # /Fields array references the very same dictionaries, and an array cannot
    # hold two copies of one object. Everything else stays inline.
    entries =
      Enum.map(annotations, fn annotation ->
        case Map.fetch(tagged, Map.get(annotation, :id)) do
          {:ok, {object_id, _key}} -> "#{object_id} 0 R"
          :error -> annotation_dictionary(annotation, page_object_refs, tagged)
        end
      end)

    indirect = Enum.map(widget_refs, fn id -> "#{id} 0 R" end)
    " /Annots [#{Enum.join(entries ++ indirect, " ")}]"
  end

  # The branch point between the two shapes an annotation can take, and the
  # reason there are two.
  #
  # An annotation needs an object number only when something has to point at
  # it, and only a tagged one does - /OBJR names an object, and an inline
  # dictionary has no name. Promoting every annotation unconditionally would be
  # simpler to read, and it would also renumber every object in every document
  # that has a link, tagged or not, for the benefit of the tagged ones alone.
  # That is not a trade worth making in a fix release: this shipped to correct
  # non-conformant output, and it should not move bytes for anyone whose output
  # was already correct. Verified across all eight examples - only tagged
  # documents changed.
  #
  # Revisit at 1.0. If tagging becomes the default posture rather than an
  # opt-in, uniform promotion is cleaner than carrying this fork forever, and a
  # major version is where renumbering everyone's objects is allowed.
  defp build_link_annotation_objects(pdf, page_object_refs, page_numbers, start_id) do
    associated =
      pdf.structure_tree
      |> Structure.flatten()
      |> Enum.flat_map(&Map.get(&1, :annotation_ids, []))
      |> MapSet.new()

    promoted =
      page_numbers
      |> Enum.flat_map(&PDF.page_annotations(pdf, &1))
      |> Enum.filter(&MapSet.member?(associated, Map.get(&1, :id)))

    # /StructParent and /StructParents index the same number tree, so the keys
    # come from one counter: pages take 0..n-1, annotations continue from n.
    tagged =
      promoted
      |> Enum.with_index()
      |> Map.new(fn {annotation, offset} ->
        {annotation.id, {start_id + offset, length(page_numbers) + offset}}
      end)

    objects = Enum.map(promoted, &annotation_dictionary(&1, page_object_refs, tagged))

    {tagged, objects}
  end

  # Each owned widget's object number, in field order, as the builders below
  # allocate them - a field's own number, or a radio group's kid numbers after
  # its parent, three objects to a button - and its /StructParent key, after
  # every key already taken. assert_widget_numbering!/3 checks the numbers
  # against what the builders wrote.
  defp add_widget_keys(tagged, form_fields, start_id, page_numbers) do
    {owned, _next} =
      Enum.flat_map_reduce(form_fields, start_id, fn field, id ->
        next = id + form_field_object_count([field])

        owned =
          case field do
            %{type: :radio, widgets: widgets} ->
              widgets
              |> Enum.with_index()
              |> Enum.filter(fn {widget, _i} -> Map.has_key?(widget, :annotation_id) end)
              |> Enum.map(fn {widget, i} -> {widget.annotation_id, id + 1 + 3 * i} end)

            %{annotation_id: annotation_id} ->
              [{annotation_id, id}]

            _ ->
              []
          end

        {owned, next}
      end)

    base = length(page_numbers) + map_size(tagged)

    owned
    |> Enum.with_index(base)
    |> Enum.reduce(tagged, fn {{annotation_id, object_id}, key}, acc ->
      Map.put(acc, annotation_id, {object_id, key})
    end)
  end

  # The key each owned widget writes as /StructParent.
  defp put_struct_parents(form_fields, tagged) do
    key = fn id ->
      case Map.fetch(tagged, id) do
        {:ok, {_object_id, key}} -> key
        :error -> nil
      end
    end

    Enum.map(form_fields, fn
      %{type: :radio, widgets: widgets} = field ->
        %{
          field
          | widgets:
              Enum.map(widgets, fn widget ->
                Map.put(widget, :struct_parent, key.(Map.get(widget, :annotation_id)))
              end)
        }

      field ->
        Map.put(field, :struct_parent, key.(Map.get(field, :annotation_id)))
    end)
  end

  defp widget_struct_parent_entry(%{struct_parent: key}) when is_integer(key),
    do: " /StructParent #{key}"

  defp widget_struct_parent_entry(_widget), do: ""

  # A Form element names its widget by object number through /OBJR, and that
  # number was worked out before the widget was written. A miscount would point
  # a Form at some other object while every key still looked present, so it is
  # checked rather than trusted.
  defp assert_widget_numbering!(tagged, widget_refs, form_fields) do
    written = MapSet.new(widget_refs, fn {object_id, _page_number} -> object_id end)

    owned =
      Enum.flat_map(form_fields, fn
        %{type: :radio, widgets: widgets} -> Enum.map(widgets, &Map.get(&1, :annotation_id))
        field -> [Map.get(field, :annotation_id)]
      end)

    for annotation_id <- owned, annotation_id != nil do
      {object_id, _key} = Map.fetch!(tagged, annotation_id)

      unless MapSet.member?(written, object_id) do
        raise "widget numbering: annotation #{annotation_id} was given object " <>
                "#{object_id}, which is not a widget"
      end
    end

    :ok
  end

  # How many objects each field's builder below writes, by type: a radio group
  # its parent and, per button, a kid with an on and an off appearance; a
  # checkbox the field and both states; a push button, a text or choice field
  # and a visible signature field the field and one appearance; an invisible
  # signature field the field alone.
  defp form_field_object_count(form_fields) do
    Enum.reduce(form_fields, 0, fn
      %{type: :radio, widgets: widgets}, count ->
        count + 1 + 3 * length(widgets)

      %{type: :checkbox}, count ->
        count + 3

      %{type: :signature, rect: rect}, count ->
        if Appearance.zero_size?(rect), do: count + 1, else: count + 2

      %{type: type}, count when type in [:push_button, :text, :choice] ->
        count + 2

      _field, count ->
        count + 1
    end)
  end

  defp build_form_field_objects([], _page_object_refs, _start_id, _signing), do: {[], [], []}

  defp build_form_field_objects(form_fields, page_object_refs, start_id, context) do
    form_fields = Enum.map(form_fields, &attach_signature_ref(&1, context))

    {built, _next_id} =
      Enum.map_reduce(form_fields, start_id, fn
        %{type: type} = field, id when type in [:text, :choice] ->
          build_variable_text_field(field, page_object_refs, id, context)

        %{type: type} = field, id when type in [:push_button, :signature] ->
          build_drawn_field(field, page_object_refs, id, context)

        field, id ->
          build_form_field(field, page_object_refs, id, context.stream_refs.compress?)
      end)

    {
      Enum.map(built, & &1.field_ref),
      Enum.flat_map(built, & &1.widget_refs),
      Enum.flat_map(built, & &1.objects)
    }
  end

  defp attach_signature_ref(%{type: :signature, name: name} = field, %{
         signature_field: name,
         signature_ref: reference
       })
       when is_integer(reference) do
    Map.put(field, :signature_ref, reference)
  end

  defp attach_signature_ref(field, _signing), do: field

  # A radio group is the one field that cannot be a single object: the value
  # lives on the parent and each button is its own annotation, so it becomes a
  # parent plus a kid per button. Each kid also needs a pair of appearance
  # streams, because a radio button's export value *is* the name of its "on"
  # appearance state - there is nowhere else to record it.
  defp build_form_field(%{type: :radio} = field, page_object_refs, id, compress?) do
    {kids, next_id} =
      Enum.map_reduce(field.widgets, id + 1, fn widget, kid_id ->
        {{widget, kid_id, kid_id + 1, kid_id + 2}, kid_id + 3}
      end)

    # Object order must match the ids allocated above, since bodies are written
    # sequentially from the same starting id.
    kid_objects =
      Enum.flat_map(kids, fn {widget, _kid_id, on_id, off_id} ->
        page_ref = Map.fetch!(page_object_refs, widget.page_number)

        [
          radio_kid_object_body(field, widget, id, page_ref, on_id, off_id),
          radio_appearance_object_body(widget, :on, compress?),
          radio_appearance_object_body(widget, :off, compress?)
        ]
      end)

    widget_refs =
      Enum.map(kids, fn {widget, kid_id, _on_id, _off_id} -> {kid_id, widget.page_number} end)

    built = %{
      field_ref: id,
      widget_refs: widget_refs,
      objects: [radio_parent_object_body(field, kids) | kid_objects]
    }

    {built, next_id}
  end

  # A checkbox needs the same treatment as a radio button and for the same
  # reason: without an /AP it is drawn only by viewers that honour
  # /NeedAppearances, so it is invisible when printed, thumbnailed or
  # rasterised server-side.
  defp build_form_field(%{type: :checkbox} = field, page_object_refs, id, compress?) do
    on_id = id + 1
    off_id = id + 2
    page_ref = Map.fetch!(page_object_refs, field.page_number)

    built = %{
      field_ref: id,
      widget_refs: [{id, field.page_number}],
      objects: [
        form_field_object_body(field, page_ref, checkbox_appearance_entry(on_id, off_id)),
        checkbox_appearance_object_body(field, :on, compress?),
        checkbox_appearance_object_body(field, :off, compress?)
      ]
    }

    {built, id + 3}
  end

  defp build_form_field(field, page_object_refs, id, _compress?) do
    built = %{
      field_ref: id,
      widget_refs: [{id, field.page_number}],
      objects: [form_field_object_body(field, Map.fetch!(page_object_refs, field.page_number))]
    }

    {built, id + 1}
  end

  # A push button's face is entirely appearance - it has no value to render -
  # so without a stream there is nothing to see at all. A visible signature
  # field carries one too, empty or with its :label, as every annotation
  # must (PDFA-2B 6.3.3-1); an invisible one, with a zero rectangle, carries
  # none, which that rule exempts. An embedded font's /DA names the size the
  # appearance draws at, as a text field's does.
  defp build_drawn_field(field, page_object_refs, id, context) do
    page_ref = Map.fetch!(page_object_refs, field.page_number)

    case Map.fetch(context.appearances, field.name) do
      {:ok, appearance} ->
        appearance_id = id + 1

        built = %{
          field_ref: id,
          widget_refs: [{id, field.page_number}],
          objects: [
            form_field_object_body(
              drawn_field_appearance_size(field, appearance),
              page_ref,
              drawn_field_declaration(field, appearance) <>
                " /AP << /N #{appearance_id} 0 R >>"
            ),
            drawn_appearance_object_body(
              field,
              appearance,
              context.stream_refs,
              context.dr_font_refs
            )
          ]
        }

        {built, id + 2}

      :error ->
        build_form_field(field, page_object_refs, id, context.stream_refs.compress?)
    end
  end

  # A text or choice field's widget, then its appearance stream: the value as
  # Tincture lays it out, so the field displays the same in every viewer.
  defp build_variable_text_field(field, page_object_refs, id, context) do
    appearance = Map.fetch!(context.appearances, field.name)
    appearance_id = id + 1
    page_ref = Map.fetch!(page_object_refs, field.page_number)

    entries =
      quadding_entry(field) <>
        top_index_entry(appearance.top_index) <>
        border_declaration(field.border, appearance.border) <>
        " /AP << /N #{appearance_id} 0 R >>"

    built = %{
      field_ref: id,
      widget_refs: [{id, field.page_number}],
      objects: [
        form_field_object_body(default_appearance_size(field, appearance), page_ref, "", entries),
        appearance_object_body(field, appearance, context.stream_refs, context.dr_font_refs)
      ]
    }

    {built, id + 2}
  end

  # An auto-sized field in an embedded font names in /DA the size its
  # appearance resolved, not 0. Acrobat Reader (2026.002.22031) does not
  # redraw such a field at auto size after an edit to a value its embedded
  # font draws alone: the stale appearance stays, showing the old value while
  # /V holds the new one. At the resolved size it redraws. A standard-14 field
  # keeps 0, which Reader redraws, re-fitting the size.
  defp default_appearance_size(%{size: 0, font: font} = field, appearance) do
    if Font.standard_font?(font), do: field, else: %{field | size: appearance.size}
  end

  defp default_appearance_size(field, _appearance), do: field

  # A push button's /DA names the size its caption is drawn at, for every
  # font, never 0: Acrobat Reader redraws a button from /MK /CA and /DA when
  # it loses focus or the form is reset, and at 0 Tf it draws the caption at
  # a size of its own. A signature field follows the text-field rule.
  defp drawn_field_appearance_size(%{type: :push_button, size: 0} = field, appearance),
    do: %{field | size: appearance.size}

  defp drawn_field_appearance_size(field, appearance),
    do: default_appearance_size(field, appearance)

  # A drawn field declares what its appearance draws. A push button's frame
  # is part of its face; a signature field's border is the text field's, so
  # it is declared as a text field's is, for a viewer or signing tool that
  # draws a new appearance from the widget's declarations.
  defp drawn_field_declaration(%{type: :push_button} = field, appearance),
    do: push_button_declaration(field, appearance.content)

  defp drawn_field_declaration(%{type: :signature} = field, appearance),
    do: border_declaration(field.border, appearance.border)

  # A push button declares what its appearance draws, for a viewer that
  # draws a new one: Acrobat Reader does so when the button loses focus or
  # the form is reset, from the widget's declarations alone. /MK's /BC is the
  # frame's stroke colour, /BG the face's fill colour and /CA the caption,
  # which is for button fields only (ISO 32000-1 Table 189), so a signature's
  # :label is not written there; /BS's /W is the frame's width. Each is
  # taken from the appearance's own
  # operations, so the declaration and the drawing cannot disagree. Nothing
  # else from /MK is written.
  defp push_button_declaration(%{type: :push_button} = field, operations) do
    frame = first_operand(operations, :set_stroke_color)
    face = first_operand(operations, :set_fill_color)
    width = first_operand(operations, :set_line_width)

    caption =
      case Map.get(field, :label) do
        nil -> ""
        label -> " /CA #{Object.format_text(label)}"
      end

    " /MK << /BC #{color_array(frame)} /BG #{color_array(face)}#{caption} >>" <>
      " /BS << /W #{Object.num(width)} >>"
  end

  defp first_operand(operations, operator) do
    Enum.find_value(operations, fn
      {^operator, operand} -> operand
      _op -> nil
    end)
  end

  defp color_array(color) do
    components = if is_tuple(color), do: Tuple.to_list(color), else: [color]
    "[#{Enum.map_join(components, " ", &Object.num/1)}]"
  end

  # A bordered field declares its border: /MK's /BC, the colour its appearance
  # strokes the border in, and /BS's /W, the same width, for a viewer that
  # draws a new appearance after an edit. /Border gives a width but no
  # colour. Nothing else from /MK is written.
  defp border_declaration({_horizontal, _vertical, width}, border_ops) when width > 0 do
    " /MK << /BC #{color_array(first_operand(border_ops, :set_stroke_color))} >>" <>
      " /BS << /W #{Object.num(width)} >>"
  end

  defp border_declaration(_border, _border_ops), do: ""

  defp quadding_entry(%{align: :center}), do: " /Q 1"
  defp quadding_entry(%{align: :right}), do: " /Q 2"
  defp quadding_entry(_field), do: ""

  defp top_index_entry(nil), do: ""
  defp top_index_entry(index), do: " /TI #{index}"

  # The stream's font is the /DR font under the /DA alias (ISO 32000-1
  # 12.7.3.3: its resources come from /DR), so the Tf in it is the /DA's own,
  # and the resource is the /DR object itself: one object per font. A standard
  # font is drawn in WinAnsi, the encoding /DR gives it; an embedded one
  # through Identity-H, as page text is. The border is drawn outside the /Tx
  # marked content, which a viewer regenerating the appearance replaces.
  defp appearance_object_body(field, appearance, refs, dr_font_refs) do
    form_xobject(
      {0, 0, appearance.width, appearance.height},
      widget_stream(
        {:tx, appearance.border, appearance.content},
        [widget_font(field, dr_font_refs)],
        refs
      ),
      refs.compress?
    )
  end

  # A widget appearance's content and resources. Each font is named by the
  # field's /DA alias and given as its resource value, the /DR object. A text
  # mode, when given, overrides how the font's strings are encoded. A
  # variable-text appearance, {:tx, border, content}, has its content inside
  # /Tx marked content and its border before it.
  defp widget_stream(operations, fonts, refs) do
    aliases = %{
      fonts: Map.new(fonts, fn %{name: name, alias: "/" <> bare} -> {name, bare} end),
      states: %{},
      shadings: %{}
    }

    refs =
      Enum.reduce(fonts, refs, fn
        %{text_mode: nil}, acc -> acc
        %{name: name, text_mode: mode}, acc -> put_in(acc.embedded_font_text_modes[name], mode)
      end)

    content =
      case operations do
        {:tx, border, inner} ->
          content_stream(border, aliases, refs) <>
            "/Tx BMC\n" <> content_stream(inner, aliases, refs) <> "EMC\n"

        operations ->
          content_stream(operations, aliases, refs)
      end

    resources =
      case fonts do
        [] -> ""
        fonts -> " /Font << #{Enum.map_join(fonts, " ", &"#{&1.alias} #{&1.resource}")} >>"
      end

    {content, resources}
  end

  # For every other type the field and its on-page widget are one object. The
  # specification allows splitting them, but that is only needed when one field
  # has several widgets, which only a radio group has.
  defp form_field_object_body(field, page_ref), do: form_field_object_body(field, page_ref, "")

  defp form_field_object_body(field, page_ref, appearance_entry),
    do: form_field_object_body(field, page_ref, appearance_entry, "")

  # `trailing_entries` follow /TU: a text or choice field's /Q, /TI and /AP,
  # so that every key a 0.3.x widget carried keeps its place.
  defp form_field_object_body(field, page_ref, appearance_entry, trailing_entries) do
    {x1, y1, x2, y2} = field.rect

    rect =
      "[#{Object.num(x1)} #{Object.num(y1)} #{Object.num(x2)} #{Object.num(y2)}]"

    "<< /Type /Annot /Subtype /Widget /FT #{field_type_name(field.type)}" <>
      " /T #{Object.format_text(field.name)}" <>
      " /Rect #{rect} /P #{page_ref} 0 R" <>
      " /F 4" <>
      flags_entry(field.flags) <>
      annotation_border_entry_for(field.border) <>
      default_appearance_key(field) <>
      field_value_entries(field) <>
      signature_value_entry(field) <>
      max_length_entry(field) <>
      options_entry(field) <>
      button_action_entry(field) <>
      appearance_entry <>
      tooltip_entry(field) <> trailing_entries <> widget_struct_parent_entry(field) <> " >>"
  end

  defp signature_value_entry(%{signature_ref: reference}) when is_integer(reference),
    do: " /V #{reference} 0 R"

  defp signature_value_entry(_field), do: ""

  defp field_type_name(:text), do: "/Tx"
  defp field_type_name(:checkbox), do: "/Btn"
  defp field_type_name(:choice), do: "/Ch"
  defp field_type_name(:radio), do: "/Btn"
  defp field_type_name(:push_button), do: "/Btn"
  defp field_type_name(:signature), do: "/Sig"

  defp flags_entry(0), do: ""
  defp flags_entry(flags), do: " /Ff #{flags}"

  defp annotation_border_entry_for(:none), do: " /Border [0 0 0]"

  defp annotation_border_entry_for({horizontal, vertical, width}),
    do: " /Border [#{Object.num(horizontal)} #{Object.num(vertical)} #{Object.num(width)}]"

  # A size of 0 means auto-size: the viewer fits the text to the box.
  defp field_appearance_string(field) do
    "#{acro_form_font_alias(field.font)} #{Object.num(field.size)} Tf 0 g"
  end

  defp field_value_entries(%{type: :checkbox, value: checked}) do
    # A checkbox's states are named. /Yes for on is the near-universal
    # convention; /Off for the unchecked state is required by the spec.
    state = if checked, do: "/Yes", else: "/Off"
    " /V #{state} /DV #{state} /AS #{state}"
  end

  defp field_value_entries(%{value: ""}), do: ""

  defp field_value_entries(%{value: value}) when is_binary(value) do
    " /V #{Object.format_text(value)} /DV #{Object.format_text(value)}"
  end

  defp max_length_entry(%{max_length: max_length}) when is_integer(max_length),
    do: " /MaxLen #{max_length}"

  defp max_length_entry(_field), do: ""

  defp options_entry(%{options: options} = field) when is_list(options) do
    # Sorted when the field has the Sort flag, in the order its list-box
    # appearance draws them.
    entries =
      field |> Appearance.ordered_options() |> Enum.map_join(" ", &Object.format_text/1)

    " /Opt [#{entries}]"
  end

  defp options_entry(_field), do: ""

  defp tooltip_entry(%{tooltip: tooltip}) when is_binary(tooltip),
    do: " /TU #{Object.format_text(tooltip)}"

  defp tooltip_entry(_field), do: ""

  defp widget_refs_for_page(widget_refs, page_number) do
    for {id, widget_page} <- widget_refs, widget_page == page_number, do: id
  end

  # The parent holds the value and the flags; it is a field, not an annotation,
  # so it carries no /Rect and no /Subtype.
  defp radio_parent_object_body(field, kids) do
    kid_refs = Enum.map_join(kids, " ", fn {_widget, kid_id, _on, _off} -> "#{kid_id} 0 R" end)

    "<< /FT /Btn /T #{Object.format_text(field.name)}" <>
      flags_entry(field.flags) <>
      radio_value_entries(field.value) <>
      default_appearance_key(field) <>
      tooltip_entry(field) <>
      " /Kids [#{kid_refs}] >>"
  end

  # A name object, not a string: the value names one of the kids' appearance
  # states. /Off is the reserved name for "nothing selected".
  defp radio_value_entries(""), do: " /V /Off /DV /Off"

  defp radio_value_entries(value),
    do: " /V /#{Object.sanitize_name(value)} /DV /#{Object.sanitize_name(value)}"

  defp radio_kid_object_body(field, widget, parent_id, page_ref, on_id, off_id) do
    {x1, y1, x2, y2} = widget.rect
    rect = "[#{Object.num(x1)} #{Object.num(y1)} #{Object.num(x2)} #{Object.num(y2)}]"
    on_state = "/" <> Object.sanitize_name(widget.export_value)
    appearance_state = if field.value == widget.export_value, do: on_state, else: "/Off"

    "<< /Type /Annot /Subtype /Widget /Parent #{parent_id} 0 R" <>
      " /Rect #{rect} /P #{page_ref} 0 R /F 4" <>
      annotation_border_entry_for(field.border) <>
      " /MK << /BC [0] /BG [1] >>" <>
      " /AS #{appearance_state}" <>
      " /AP << /N << #{on_state} #{on_id} 0 R /Off #{off_id} 0 R >> >>" <>
      widget_struct_parent_entry(widget) <> " >>"
  end

  # The stream references of an appearance that draws no text and places no
  # XObject: a checkbox's or a radio button's.
  @no_font_refs %{embedded_font_text_modes: %{}, form_xobject_refs: %{}}

  # A radio button's appearance has to be a real stream: the /AP /N keys are
  # what name the export values, so there is nowhere else to put them. These
  # are deliberately plain - a ring, and a dot when selected - because a viewer
  # honouring /NeedAppearances may well replace them anyway.
  defp radio_appearance_object_body(widget, state, compress?) do
    {x1, y1, x2, y2} = widget.rect
    size = min(x2 - x1, y2 - y1)
    centre = size / 2
    radius = centre - 0.5

    ring = ring_path(centre, centre, radius) ++ [:stroke]

    operations =
      case state do
        :off -> ring
        :on -> ring ++ ring_path(centre, centre, radius * 0.5) ++ [:fill]
      end

    form_xobject(
      {0, 0, size, size},
      widget_stream([button_line_state() | operations], [], @no_font_refs),
      compress?
    )
  end

  # Black stroke and fill and a 1-point line, on one line, as checkbox and
  # radio streams have always begun: 0 G 0 g 1 w.
  defp button_line_state,
    do: {:state_line, [{:set_stroke_gray, 0}, {:set_fill_gray, 0}, {:set_line_width, 1}]}

  # Four cubic beziers, the standard circle approximation. Its own kappa, not
  # :circle's, so that the ring's bytes do not move.
  @circle_kappa 0.5523
  defp ring_path(cx, cy, r) do
    k = r * @circle_kappa

    [
      {:move_to, cx + r, cy},
      {:bezier, cx + r, cy + k, cx + k, cy + r, cx, cy + r},
      {:bezier, cx - k, cy + r, cx - r, cy + k, cx - r, cy},
      {:bezier, cx - r, cy - k, cx - k, cy - r, cx, cy - r},
      {:bezier, cx + k, cy - r, cx + r, cy - k, cx + r, cy}
    ]
  end

  defp checkbox_appearance_entry(on_id, off_id),
    do: " /AP << /N << /Yes #{on_id} 0 R /Off #{off_id} 0 R >> >>"

  defp checkbox_appearance_object_body(field, state, compress?) do
    {x1, y1, x2, y2} = field.rect
    size = min(x2 - x1, y2 - y1)

    box = {:rectangle, 0.5, 0.5, size - 1, size - 1, :stroke}

    tick =
      case state do
        :off ->
          []

        :on ->
          # A check mark as three points, stroked.
          [
            {:move_to, size * 0.22, size * 0.52},
            {:line_to, size * 0.42, size * 0.28},
            {:line_to, size * 0.78, size * 0.72},
            :stroke
          ]
      end

    form_xobject(
      {0, 0, size, size},
      widget_stream([button_line_state(), box | tick], [], @no_font_refs),
      compress?
    )
  end

  # A push button's or a signature's appearance: its border, then its content
  # (a face and caption, or a label), with no /Tx marking. When it draws text,
  # its font is the /DR object under the field's /DA alias, as every widget
  # appearance's is; with no text its resources are empty.
  defp drawn_appearance_object_body(field, appearance, refs, dr_font_refs) do
    fonts = if text_drawn?(appearance.content), do: [widget_font(field, dr_font_refs)], else: []
    operations = appearance.border ++ appearance.content

    form_xobject(
      {0, 0, appearance.width, appearance.height},
      widget_stream(operations, fonts, refs),
      refs.compress?
    )
  end

  defp text_drawn?(operations), do: Enum.any?(operations, &match?({:text_at, _, _, _, _}, &1))

  # The field's font as a widget appearance names it: the /DA alias, and the
  # /DR object. A standard font is drawn in WinAnsi, the encoding /DR gives
  # it; an embedded one through Identity-H, as page text is.
  defp widget_font(field, dr_font_refs) do
    %{
      name: field.font,
      alias: acro_form_font_alias(field.font),
      resource: "#{Map.fetch!(dr_font_refs, field.font)} 0 R",
      text_mode: if(Font.standard_font?(field.font), do: :win_ansi)
    }
  end

  # Every form XObject, public or a widget appearance: its bounding box, and
  # its content and resource entries from xobject_stream/2 or widget_stream/3.
  defp form_xobject({x1, y1, x2, y2}, {content, resources}, compress?) do
    bbox = Enum.map_join([x1, y1, x2, y2], " ", &Object.num/1)
    {content, filter} = Object.flate(content, compress?)
    length = IO.iodata_length(content)

    {:stream,
     [
       "<< /Type /XObject /Subtype /Form /BBox [#{bbox}]",
       " /Resources <<#{resources} >> /Length #{length}#{filter} >>\nstream\n"
     ], content}
  end

  defp button_action_entry(%{action: :reset}), do: " /A << /S /ResetForm >>"

  defp button_action_entry(%{action: {:url, url}}),
    do: " /A << /S /URI /URI #{Object.format_text(url)} >>"

  defp button_action_entry(%{action: {:submit, url}}),
    do:
      " /A << /S /SubmitForm /F << /Type /Filespec /FS /URL /F #{Object.format_text(url)} >>" <>
        " /Flags 4 >>"

  defp button_action_entry(_field), do: ""

  defp annotation_dictionary(
         %{type: :link, rect: {x1, y1, x2, y2}, target: target, border: border} = annotation,
         page_object_refs,
         tagged
       ) do
    rect = "[#{Object.num(x1)} #{Object.num(y1)} #{Object.num(x2)} #{Object.num(y2)}]"

    # /F 4 is the Print flag. Every annotation needs an /F, and a link that is
    # not printable is a link that vanishes when the page is put on paper.
    # Widget annotations already carried this; link annotations did not, which
    # failed ISO 19005-2 clause 6.3.2.
    "<< /Type /Annot /Subtype /Link /Rect #{rect} /F 4 #{annotation_border_entry(border)} " <>
      "#{link_target_entry(target, page_object_refs, annotation)}" <>
      annotation_contents_entry(annotation) <>
      struct_parent_entry(annotation, tagged) <> " >>"
  end

  # /Contents on an annotation is its alternate description - what a screen
  # reader announces in place of a rectangle it cannot otherwise describe.
  # Valid on any annotation, so it is written whenever the caller supplied one;
  # only a tagged document is *required* to have it.
  defp annotation_contents_entry(%{contents: contents}) when is_binary(contents),
    do: " /Contents #{Object.format_text(contents)}"

  defp annotation_contents_entry(_annotation), do: ""

  # The annotation's half of the association: /StructParent is the key under
  # which /ParentTree holds the structure element that owns this annotation.
  # Singular, and keyed into the same tree as a page's plural /StructParents -
  # what differs is the value, an element here and an array of them there.
  defp struct_parent_entry(annotation, tagged) do
    case Map.fetch(tagged, Map.get(annotation, :id)) do
      {:ok, {_object_id, key}} -> " /StructParent #{key}"
      :error -> ""
    end
  end

  # A zero-width border is the sane default: viewers otherwise draw a black box
  # around every link.
  defp annotation_border_entry(:none), do: "/Border [0 0 0]"

  defp annotation_border_entry({horizontal, vertical, width}),
    do: "/Border [#{Object.num(horizontal)} #{Object.num(vertical)} #{Object.num(width)}]"

  defp link_target_entry({:url, url}, _page_object_refs, _annotation) do
    "/A << /S /URI /URI #{Object.format_text(url)} >>"
  end

  # A link into another file. /F is a file specification in string form,
  # resolved by the reader against the document that carries it.
  #
  # The 1-based to 0-based conversion happens here and nowhere else. The API
  # counts pages from 1 everywhere, so {:file, path, 13} is the thirteenth page
  # and serialises as /D [12 /Fit]. Exposing the raw index would make "page"
  # mean two different things depending on the target type, and the resulting
  # off-by-one lands in a document the author no longer has, pointing at the
  # wrong page rather than failing visibly. Confirmed against SumatraPDF:
  # /D [12 /Fit] opens the thirteenth page.
  #
  # Note what cannot be checked. A {:page, n} pointing nowhere raises below,
  # because the document knows its own pages. A {:file, path, n} pointing
  # nowhere can never be detected, because Tincture never reads the target -
  # not the path, not the page count. n > 0 at normalisation is the only
  # validation this will ever have.
  defp link_target_entry({:file, path, page_number}, _page_object_refs, annotation) do
    "/A << /S /GoToR /F #{Object.format_text(path)} /D [#{page_number - 1} /Fit]" <>
      new_window_entry(annotation) <> " >>"
  end

  # /D is required on a remote go-to action (ISO 32000-1 Table 200), so a link
  # to the document as a whole names its first page. /XYZ with null
  # coordinates leaves position and zoom to the reader; /Fit would impose a
  # zoom. SumatraPDF also opens the first page when /D is absent, but that is
  # the reader's leniency, not the specification.
  defp link_target_entry({:file, path}, _page_object_refs, annotation) do
    "/A << /S /GoToR /F #{Object.format_text(path)} /D [0 /XYZ null null null]" <>
      new_window_entry(annotation) <> " >>"
  end

  defp link_target_entry({:page, page_number}, page_object_refs, _annotation) do
    case Map.fetch(page_object_refs, page_number) do
      {:ok, object_id} ->
        # /XYZ with null coordinates means "top of the page, keep the current
        # zoom", the least surprising behaviour for a cross-reference.
        "/Dest [#{object_id} 0 R /XYZ null null null]"

      :error ->
        # Page links may be created before their target page exists, so this is
        # the first point at which a dangling reference can be detected.
        raise ArgumentError,
              "link points at page #{page_number}, which does not exist in the document"
    end
  end

  # Only ever written when the caller said something. Omitting the key leaves
  # the choice to the reader's viewer, which is a different instruction from
  # writing false.
  defp new_window_entry(%{new_window: true}), do: " /NewWindow true"
  defp new_window_entry(%{new_window: false}), do: " /NewWindow false"
  defp new_window_entry(_annotation), do: ""

  # A page's /Resources is required even when its content uses nothing: ISO
  # 32000-1 Table 30, "If the page requires no resources, the value of this
  # entry shall be an empty dictionary. Omitting the entry entirely indicates
  # that the resources shall be inherited from an ancestor node in the page
  # tree", and /Pages carries none to inherit. A form XObject always writes
  # it too, from the same entries.
  defp resource_dictionary(entries) do
    case resource_entries(entries) do
      "" -> " /Resources << >>"
      inner -> " /Resources <<#{inner} >>"
    end
  end

  # The entries of a resource dictionary, each preceded by a space.
  defp resource_entries({font_resources, xobject_resources, gs_resources, shading_resources}) do
    []
    |> maybe_add_resource("/Font << #{font_resources} >>", font_resources)
    |> maybe_add_resource("/XObject << #{xobject_resources} >>", xobject_resources)
    |> maybe_add_resource("/ExtGState << #{gs_resources} >>", gs_resources)
    |> maybe_add_resource("/Shading << #{shading_resources} >>", shading_resources)
    |> Enum.map_join(&(" " <> &1))
  end

  # Graphics states and shadings are written directly into the page's resource
  # dictionary rather than as indirect objects. Both are plain dictionaries -
  # neither carries a stream - so nothing requires an object number, and not
  # allocating one means adding a gradient does not renumber every object after
  # it, and leaves the bytes of a document that uses neither untouched.
  @doc false
  @spec ext_gstate_resources([PDF.op()]) :: {%{optional(tuple()) => String.t()}, String.t()}
  def ext_gstate_resources(operations) do
    states =
      operations
      |> Enum.flat_map(fn
        {:set_alpha, fill_alpha, stroke_alpha} -> [{fill_alpha, stroke_alpha}]
        _ -> []
      end)
      |> Enum.uniq()

    aliases =
      states
      |> Enum.with_index()
      |> Map.new(fn {state, index} -> {state, "GS#{index}"} end)

    resources =
      Enum.map_join(states, " ", fn {fill_alpha, stroke_alpha} = state ->
        "/#{Map.fetch!(aliases, state)} << /Type /ExtGState" <>
          " /ca #{Object.num(fill_alpha)} /CA #{Object.num(stroke_alpha)} >>"
      end)

    {aliases, resources}
  end

  @doc false
  @spec shading_resources([PDF.op()]) :: {%{optional(map()) => String.t()}, String.t()}
  def shading_resources(operations) do
    shadings =
      operations
      |> Enum.flat_map(fn
        {:shading, _x, _y, _width, _height, shading} -> [shading]
        _ -> []
      end)
      |> Enum.uniq()

    aliases =
      shadings
      |> Enum.with_index()
      |> Map.new(fn {shading, index} -> {shading, "Sh#{index}"} end)

    resources =
      Enum.map_join(shadings, " ", fn shading ->
        "/#{Map.fetch!(aliases, shading)} #{shading_dictionary(shading)}"
      end)

    {aliases, resources}
  end

  defp shading_dictionary(%{type: type, coords: coords, stops: stops, extend: {start?, stop?}}) do
    "<< /ShadingType #{shading_type_number(type)} /ColorSpace /DeviceRGB" <>
      " /Coords [#{Enum.map_join(coords, " ", &shading_number/1)}]" <>
      " /Function #{shading_function(stops)}" <>
      " /Extend [#{start?} #{stop?}] >>"
  end

  defp shading_type_number(:axial), do: 2
  defp shading_type_number(:radial), do: 3

  # Centre and radius arithmetic divides, so a rectangle given in integers
  # still produces floats, and `Object.num/1` would write "300.0" where "300"
  # says the same thing in fewer bytes. Local to shadings on purpose: changing
  # Object.num would rewrite every document ever produced.
  defp shading_number(value) when is_float(value) do
    truncated = trunc(value)
    if value == truncated, do: Object.num(truncated), else: Object.num(value)
  end

  defp shading_number(value), do: Object.num(value)

  # Two stops interpolate directly. More than two are stitched: one
  # interpolation per adjacent pair, with /Bounds naming the offsets where one
  # hands over to the next, which is how the format expresses a multi-stop
  # gradient at all.
  defp shading_function([{_first_offset, from}, {_last_offset, to}]) do
    interpolation_function(from, to)
  end

  defp shading_function(stops) do
    pairs = Enum.chunk_every(stops, 2, 1, :discard)

    functions =
      Enum.map_join(pairs, " ", fn [{_from_offset, from}, {_to_offset, to}] ->
        interpolation_function(from, to)
      end)

    bounds =
      stops
      |> Enum.drop(1)
      |> Enum.drop(-1)
      |> Enum.map_join(" ", fn {offset, _colour} -> shading_number(offset) end)

    encode = Enum.map_join(pairs, " ", fn _pair -> "0 1" end)

    "<< /FunctionType 3 /Domain [0 1] /Functions [#{functions}]" <>
      " /Bounds [#{bounds}] /Encode [#{encode}] >>"
  end

  defp interpolation_function({r0, g0, b0}, {r1, g1, b1}) do
    "<< /FunctionType 2 /Domain [0 1]" <>
      " /C0 [#{shading_number(r0)} #{shading_number(g0)} #{shading_number(b0)}]" <>
      " /C1 [#{shading_number(r1)} #{shading_number(g1)} #{shading_number(b1)}] /N 1 >>"
  end

  defp maybe_add_resource(resources, _entry, ""), do: resources
  defp maybe_add_resource(resources, entry, _), do: resources ++ [entry]

  defp image_object_body(image, smask_id) do
    color_space = image_color_space_name(image.color_space)
    length = byte_size(image.data)
    {filter_name, decode_parms} = image_filter_and_decode_parms(image)
    smask_ref = if is_integer(smask_id), do: " /SMask #{smask_id} 0 R", else: ""

    {:stream,
     [
       "<< /Type /XObject /Subtype /Image /Width ",
       Integer.to_string(image.width),
       " /Height ",
       Integer.to_string(image.height),
       " /ColorSpace ",
       color_space,
       " /BitsPerComponent ",
       Integer.to_string(image.bits_per_component),
       filter_name,
       decode_parms,
       smask_ref,
       " /Length ",
       Integer.to_string(length),
       " >>\nstream\n"
     ], image.data}
  end

  # ISO 32000-1 14.8.2.2.2, Table 330. A header, a footer and a watermark are
  # pagination artifacts of that subtype.
  defp artifact_properties(:header), do: "/Type /Pagination /Subtype /Header"
  defp artifact_properties(:footer), do: "/Type /Pagination /Subtype /Footer"
  defp artifact_properties(:watermark), do: "/Type /Pagination /Subtype /Watermark"
  defp artifact_properties(:pagination), do: "/Type /Pagination"
  defp artifact_properties(:layout), do: "/Type /Layout"
  defp artifact_properties(:page), do: "/Type /Page"
  defp artifact_properties(:background), do: "/Type /Background"

  defp alpha_image_object_body(image) do
    alpha_data = Map.fetch!(image, :alpha_data)
    decode_parms = Map.get(image, :alpha_decode_parms)

    {:stream,
     [
       "<< /Type /XObject /Subtype /Image /Width ",
       Integer.to_string(image.width),
       " /Height ",
       Integer.to_string(image.height),
       " /ColorSpace /DeviceGray /BitsPerComponent ",
       Integer.to_string(image.bits_per_component),
       " /Filter /FlateDecode",
       format_decode_parms(decode_parms),
       " /Length ",
       Integer.to_string(byte_size(alpha_data)),
       " >>\nstream\n"
     ], alpha_data}
  end

  defp image_filter_and_decode_parms(%{format: :jpeg}), do: {" /Filter /DCTDecode", ""}

  defp image_filter_and_decode_parms(%{format: :png} = image) do
    {" /Filter /FlateDecode", format_decode_parms(Map.get(image, :decode_parms))}
  end

  defp format_decode_parms(nil), do: ""

  defp format_decode_parms(decode_parms) do
    predictor = Map.fetch!(decode_parms, :predictor)
    colors = Map.fetch!(decode_parms, :colors)
    bits = Map.fetch!(decode_parms, :bits_per_component)
    columns = Map.fetch!(decode_parms, :columns)

    " /DecodeParms << /Predictor #{predictor} /Colors #{colors} /BitsPerComponent #{bits} /Columns #{columns} >>"
  end

  defp image_color_space_name(:device_gray), do: "/DeviceGray"
  defp image_color_space_name(:device_rgb), do: "/DeviceRGB"
  defp image_color_space_name(:device_cmyk), do: "/DeviceCMYK"

  defp shown_text(text, :win_ansi_page), do: Object.format_page_text(text)
  defp shown_text(text, text_mode), do: FontEmbed.format_text(text, text_mode)

  defp content_stream(operations, aliases, refs) do
    %{fonts: font_aliases, states: gs_aliases, shadings: shading_aliases} = aliases
    embedded_font_text_modes = refs.embedded_font_text_modes

    operations
    |> PathState.written_order()
    |> Enum.map_join("", fn
      # Ends a path nothing painted; see Tincture.PDF.PathState. The public
      # functions raise before a path can be left open at a page change, at
      # export, before text, an image, a gradient, q, Q or the start of
      # marked content, and at the end of a tag/4 or artifact/2 callback
      # which left a path open. This is reached only through
      # Tincture.PDF.append_current_op/2. It stays as the guarantee that no
      # stream ends inside a path or holds those operators inside one.
      :end_path ->
        "n\n"

      {:begin_marked_content, tag, mcid} ->
        "/#{tag} <</MCID #{mcid}>> BDC\n"

      {:begin_artifact} ->
        "/Artifact BMC\n"

      {:begin_artifact, type} ->
        "/Artifact <<#{artifact_properties(type)}>> BDC\n"

      {:begin_replacement_text, text} ->
        utf16 = :unicode.characters_to_binary(text, :utf8, {:utf16, :big})
        "/Span <</ActualText <FEFF#{Base.encode16(utf16)}>>> BDC\n"

      {:end_marked_content} ->
        "EMC\n"

      {:text_at, x, y, text, {font_name, size}} ->
        font_ref = Map.fetch!(font_aliases, font_name)
        encoded_text = shown_text(text, Map.get(embedded_font_text_modes, font_name, :pdf_text))

        "BT\n/#{font_ref} #{Object.num(size)} Tf\n#{Object.num(x)} #{Object.num(y)} Td\n#{encoded_text} Tj\nET\n"

      {:text_at_rotated, x, y, angle_degrees, text, {font_name, size}} ->
        font_ref = Map.fetch!(font_aliases, font_name)
        encoded_text = shown_text(text, Map.get(embedded_font_text_modes, font_name, :pdf_text))
        {a, b, c, d} = rotation_matrix(angle_degrees)

        "BT\n/#{font_ref} #{Object.num(size)} Tf\n#{Object.num(a)} #{Object.num(b)} #{Object.num(c)} #{Object.num(d)} #{Object.num(x)} #{Object.num(y)} Tm\n#{encoded_text} Tj\nET\n"

      {:line, x1, y1, x2, y2, paint} ->
        "#{Object.num(x1)} #{Object.num(y1)} m\n#{Object.num(x2)} #{Object.num(y2)} l\n" <>
          paint_operator(paint)

      {:rectangle, x, y, width, height, paint} ->
        "#{Object.num(x)} #{Object.num(y)} #{Object.num(width)} #{Object.num(height)} re\n" <>
          paint_operator(paint)

      {:circle, cx, cy, radius, paint} ->
        bezier_circle(cx, cy, radius) <> paint_operator(paint)

      {:set_stroke_color, {r, g, b}} ->
        "#{Object.num(r)} #{Object.num(g)} #{Object.num(b)} RG\n"

      {:set_fill_color, {r, g, b}} ->
        "#{Object.num(r)} #{Object.num(g)} #{Object.num(b)} rg\n"

      # The widget appearances' own operations (Tincture.PDF.Appearance's
      # widget_op/0); no public function takes them.
      {:set_stroke_gray, gray} ->
        "#{Object.num(gray)} G\n"

      {:set_fill_gray, gray} ->
        "#{Object.num(gray)} g\n"

      {:state_line, state_ops} ->
        state_ops
        |> content_stream(aliases, refs)
        |> String.trim_trailing("\n")
        |> String.replace("\n", " ")
        |> Kernel.<>("\n")

      {:move_to, x, y} ->
        "#{Object.num(x)} #{Object.num(y)} m\n"

      {:line_to, x, y} ->
        "#{Object.num(x)} #{Object.num(y)} l\n"

      {:bezier, x1, y1, x2, y2, x3, y3} ->
        "#{Object.num(x1)} #{Object.num(y1)} #{Object.num(x2)} #{Object.num(y2)} #{Object.num(x3)} #{Object.num(y3)} c\n"

      :stroke ->
        "S\n"

      :fill ->
        "f\n"

      :fill_even_odd ->
        "f*\n"

      :clip ->
        "W\nn\n"

      :clip_even_odd ->
        "W*\nn\n"

      {:set_line_width, width} ->
        "#{Object.num(width)} w\n"

      {:set_line_cap, cap} ->
        "#{cap} J\n"

      {:set_line_join, join} ->
        "#{join} j\n"

      {:set_dash, pattern, phase} ->
        "[#{Enum.map_join(pattern, " ", &Object.num/1)}] #{Object.num(phase)} d\n"

      {:set_miter_limit, limit} ->
        "#{Object.num(limit)} M\n"

      :save_state ->
        "q\n"

      :restore_state ->
        "Q\n"

      {:image, x, y, width, height, image_id} ->
        "q\n#{Object.num(width)} 0 0 #{Object.num(height)} #{Object.num(x)} #{Object.num(y)} cm\n/Im#{image_id} Do\nQ\n"

      {:set_alpha, fill_alpha, stroke_alpha} ->
        "/#{Map.fetch!(gs_aliases, {fill_alpha, stroke_alpha})} gs\n"

      # `sh` fills the current clip region and takes no path, so the rectangle
      # is established as a clip first. Wrapped in q/Q so the clip does not
      # outlive the gradient - a clipping path cannot be widened once set, only
      # discarded with the graphics state that carries it.
      {:shading, x, y, width, height, shading} ->
        "q\n#{Object.num(x)} #{Object.num(y)} #{Object.num(width)} #{Object.num(height)} re\n" <>
          "W\nn\n/#{Map.fetch!(shading_aliases, shading)} sh\nQ\n"

      # The placement is the CTM; the XObject has no /Matrix. Do saves and
      # restores the graphics state itself, and the q/Q here scopes the cm.
      {:form_xobject, name, x, y, scale_x, scale_y} ->
        {number, _object_id} = Map.fetch!(refs.form_xobject_refs, name)

        "q\n#{Object.num(scale_x)} 0 0 #{Object.num(scale_y)} #{Object.num(x)} #{Object.num(y)} cm\n" <>
          "/Fm#{number} Do\nQ\n"
    end)
  end

  # A path-painting operator also ends the path, which is why a shape can be
  # stroked or filled but not both by chaining two of them.
  defp paint_operator(:stroke), do: "S\n"
  defp paint_operator(:fill), do: "f\n"
  defp paint_operator(:fill_even_odd), do: "f*\n"
  defp paint_operator(:fill_and_stroke), do: "B\n"
  # :none writes no operator: the path stays open for the call that paints or
  # clips it. One that nothing paints is ended with `n` (PathState).
  defp paint_operator(:none), do: ""

  defp bezier_circle(cx, cy, radius) do
    k = radius * 0.552_284_749_831
    x0 = cx + radius
    y0 = cy

    x1 = cx + radius
    y1 = cy + k
    x2 = cx + k
    y2 = cy + radius
    x3 = cx
    y3 = cy + radius

    x4 = cx - k
    y4 = cy + radius
    x5 = cx - radius
    y5 = cy + k
    x6 = cx - radius
    y6 = cy

    x7 = cx - radius
    y7 = cy - k
    x8 = cx - k
    y8 = cy - radius
    x9 = cx
    y9 = cy - radius

    x10 = cx + k
    y10 = cy - radius
    x11 = cx + radius
    y11 = cy - k
    x12 = cx + radius
    y12 = cy

    "#{Object.num(x0)} #{Object.num(y0)} m\n" <>
      "#{Object.num(x1)} #{Object.num(y1)} #{Object.num(x2)} #{Object.num(y2)} #{Object.num(x3)} #{Object.num(y3)} c\n" <>
      "#{Object.num(x4)} #{Object.num(y4)} #{Object.num(x5)} #{Object.num(y5)} #{Object.num(x6)} #{Object.num(y6)} c\n" <>
      "#{Object.num(x7)} #{Object.num(y7)} #{Object.num(x8)} #{Object.num(y8)} #{Object.num(x9)} #{Object.num(y9)} c\n" <>
      "#{Object.num(x10)} #{Object.num(y10)} #{Object.num(x11)} #{Object.num(y11)} #{Object.num(x12)} #{Object.num(y12)} c\n"
  end

  defp rotation_matrix(angle_degrees) do
    radians = angle_degrees * :math.pi() / 180
    cos_a = normalized_trig(:math.cos(radians))
    sin_a = normalized_trig(:math.sin(radians))

    {cos_a, sin_a, -sin_a, cos_a}
  end

  defp normalized_trig(value) when abs(value) < 1.0e-12, do: 0.0
  defp normalized_trig(value), do: value
end
