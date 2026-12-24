defmodule Tincture.PDF.Structure do
  @moduledoc """
  The logical structure of a tagged document.

  An untagged PDF is a picture of a document: the bytes say where every glyph
  sits, and nothing says which glyphs form a heading, which form a table cell,
  or what order a human would read them in. Assistive technology has nothing to
  work with. Tagging adds that missing layer.

  Two halves have to agree:

    * a **structure tree** of elements — `/Document` containing `/H1` and `/P`,
      a `/Table` containing `/TR` containing `/TD` — stored in the document
      catalog;
    * **marked content** in the page's content stream, where drawing operators
      are bracketed by `BDC`/`EMC` and stamped with a marked-content id (MCID).

  An element points at its MCIDs, and a per-page number tree points back from
  each MCID to its element. An annotation is not drawn content and has no MCID,
  so it joins the tree the other way: the element names it with an `/OBJR`
  reference, and the annotation carries a `/StructParent` key into the same
  number tree. That two-way link is what lets a reader walk the
  document logically rather than by position.

  This module models the tree. See `Tincture.tag/4` for the API that builds it.

  ## Container and content elements

  Elements divide into two kinds a caller opens, and the difference decides
  whether marked content is emitted at all:

    * **containers** (`:document`, `:table`, `:tr`, `:l`…) group other elements
      and never wrap drawing operators directly. They get no MCID, because
      there is no content of their own to point at.
    * **content** elements (`:p`, `:h1`, `:td`, `:figure`…) bracket the
      operators that draw them, and carry an MCID.

  A third kind, `:form`, owns an annotation instead: one widget of a form
  field, through `/OBJR`. In a tagged document every form field call creates
  one for each of its widgets, inside the innermost open element, so it is
  never opened with `Tincture.tag/4`.

  Nesting content inside content is legal — a `:span` inside a `:p` — and the
  innermost open sequence owns whatever is drawn. The parent keeps its own MCID
  for everything outside its children.
  """

  @container_tags %{
    document: "Document",
    part: "Part",
    article: "Art",
    section: "Sect",
    div: "Div",
    table: "Table",
    thead: "THead",
    tbody: "TBody",
    tfoot: "TFoot",
    tr: "TR",
    list: "L",
    list_item: "LI",
    toc: "TOC",
    index: "Index"
  }

  @content_tags %{
    p: "P",
    h1: "H1",
    h2: "H2",
    h3: "H3",
    h4: "H4",
    h5: "H5",
    h6: "H6",
    heading: "H",
    th: "TH",
    td: "TD",
    label: "Lbl",
    list_body: "LBody",
    caption: "Caption",
    figure: "Figure",
    formula: "Formula",
    quote: "Quote",
    block_quote: "BlockQuote",
    code: "Code",
    note: "Note",
    reference: "Reference",
    span: "Span",
    link: "Link",
    toc_item: "TOCI"
  }

  # Elements that own an annotation rather than content. A Form element owns
  # one widget, through a single /OBJR in its /K; it carries no marked content
  # and no MCID, since ISO 14289-1 clause 7.18.4 allows a Form without a Role
  # attribute only one child. Each form field call creates its own, so no
  # caller opens one with tag/4.
  @annotation_tags %{form: "Form"}

  @type tag :: atom()
  @type t :: %{
          required(:tag) => tag(),
          required(:page_number) => pos_integer(),
          required(:mcid) => non_neg_integer() | nil,
          required(:kids) => [t()],
          optional(:continued) => [{page_number :: pos_integer(), mcid :: non_neg_integer()}],
          optional(:alt) => String.t(),
          optional(:actual_text) => String.t(),
          optional(:lang) => String.t(),
          optional(:title) => String.t(),
          optional(:scope) => :row | :column | :both,
          optional(:bbox) => {number(), number(), number(), number()}
        }

  # ISO 32000-1 §14.8.4.4 lists the inline-level structure types, and
  # §14.8.4.5 the illustrations; these are the ones Tincture's vocabulary has.
  # BibEntry, Annot, Ruby and Warichu have no tag here.
  @inline_level [:span, :quote, :note, :reference, :code, :link, :figure, :formula, :form]

  # The grouping elements (§14.8.4.2) that hold blocks rather than a line of
  # text. An inline element directly inside one of these is laid out as a
  # block, and has to say so.
  @grouping [:document, :part, :article, :section, :div]

  # Where the marked content of an element is, in the order it was drawn. An
  # element has one piece, and one more for each time it was continued, which
  # :continued holds with the last one first.
  @doc false
  @spec content(t()) :: [{pos_integer(), non_neg_integer()}]
  def content(%{mcid: nil}), do: []

  def content(element) do
    [{element.page_number, element.mcid} | element |> Map.get(:continued, []) |> Enum.reverse()]
  end

  @doc """
  Every tag this module understands, as `{atom, pdf_name}` pairs.
  """
  @spec tags() :: %{tag() => String.t()}
  def tags, do: @container_tags |> Map.merge(@content_tags) |> Map.merge(@annotation_tags)

  @doc """
  The PDF structure type name for a tag, e.g. `:h1` becomes `"H1"`.
  """
  @spec tag_name(tag()) :: String.t()
  def tag_name(tag) do
    case Map.fetch(tags(), tag) do
      {:ok, name} ->
        name

      :error ->
        raise ArgumentError,
              "unknown structure tag: #{inspect(tag)}. Known tags: " <>
                (tags() |> Map.keys() |> Enum.sort() |> Enum.map_join(", ", &inspect/1))
    end
  end

  @doc """
  Whether a tag groups other elements rather than wrapping drawn content.

  A container gets no marked content and no MCID.
  """
  @spec container?(tag()) :: boolean()
  def container?(tag), do: Map.has_key?(@container_tags, tag)

  @doc """
  Whether a tag brackets drawing operators and so needs an MCID.
  """
  @spec content?(tag()) :: boolean()
  def content?(tag), do: Map.has_key?(@content_tags, tag)

  # Whether a tag owns an annotation rather than content or other elements:
  # `:form`. Internal; created by the form field calls, never by tag/4.
  @doc false
  @spec annotation_owning?(tag()) :: boolean()
  def annotation_owning?(tag), do: Map.has_key?(@annotation_tags, tag)

  # Whether a tag is inline-level (or an illustration) and so stays inline
  # unless its placement says otherwise. Internal to the serialiser.
  @doc false
  @spec inline_level?(tag()) :: boolean()
  def inline_level?(tag), do: tag in @inline_level

  # Whether a tag is a grouping element, whose children are laid out as
  # blocks. Internal to the serialiser.
  @doc false
  @spec grouping?(tag()) :: boolean()
  def grouping?(tag), do: tag in @grouping

  @doc """
  Walk a tree of elements depth-first, parents before children.

  This is the order elements are written as objects, so an element's id is
  always lower than its children's.
  """
  @spec flatten([t()]) :: [t()]
  def flatten(elements) when is_list(elements) do
    Enum.flat_map(elements, fn element ->
      [element | flatten(element.kids)]
    end)
  end

  @doc """
  Whether a tree contains anything at all.
  """
  @spec empty?([t()]) :: boolean()
  def empty?(elements), do: elements == []
end
