defmodule Tincture.PDF do
  @moduledoc """
  Internal PDF state container.
  """

  alias Tincture.Font
  alias Tincture.Font.EmbeddingPermission
  alias Tincture.Font.TTF
  alias Tincture.PDF.Accessibility
  alias Tincture.PDF.Attachment
  alias Tincture.PDF.Facturx
  alias Tincture.PDF.FigureBounds
  alias Tincture.PDF.Object
  alias Tincture.PDF.Ops
  alias Tincture.PDF.Page
  alias Tincture.PDF.Sign
  alias Tincture.PDF.Structure
  alias Tincture.PDF.TextExtent
  alias Tincture.PDF.WinAnsi
  require Logger

  @type page_size :: :a4 | :letter | :legal | {number(), number()}
  @type font :: {String.t(), number()}
  @type rgb :: {number(), number(), number()}
  @type embedded_font_subset_mode :: :none | :ascii_basic | :used_text
  @type ttf_metrics :: map()
  @type embedded_font_option ::
          {:subset, embedded_font_subset_mode()}
          | {:enforce_embedding_permissions, boolean()}
  @type text_op :: {:text_at, number(), number(), String.t(), font()}
  @type text_rotated_op :: {:text_at_rotated, number(), number(), number(), String.t(), font()}
  @type paint :: :stroke | :fill | :fill_even_odd | :fill_and_stroke | :none
  @type draw_op :: {:line, number(), number(), number(), number(), paint()}
  @type rect_op :: {:rectangle, number(), number(), number(), number(), paint()}
  @type circle_op :: {:circle, number(), number(), number(), paint()}
  @type move_to_op :: {:move_to, number(), number()}
  @type line_to_op :: {:line_to, number(), number()}
  @type bezier_op :: {:bezier, number(), number(), number(), number(), number(), number()}
  @type stroke_op :: :stroke
  @type fill_op :: :fill
  @type fill_even_odd_op :: :fill_even_odd
  @type clip_op :: :clip
  @type clip_even_odd_op :: :clip_even_odd
  @type line_style_op ::
          {:set_line_width, number()}
          | {:set_line_cap, 0 | 1 | 2}
          | {:set_line_join, 0 | 1 | 2}
          | {:set_dash, [number()], number()}
          | {:set_miter_limit, number()}
  @type graphics_state_op :: :save_state | :restore_state
  @type color_op :: {:set_stroke_color, rgb()} | {:set_fill_color, rgb()}
  @type image_color_space :: :device_gray | :device_rgb | :device_cmyk
  @type embedded_font ::
          %{
            required(:format) => :ttf | :otf,
            required(:name) => String.t(),
            required(:data) => binary(),
            required(:subset) => embedded_font_subset_mode(),
            optional(:ttf_metrics) => ttf_metrics()
          }
  @type image ::
          %{
            required(:format) => :jpeg | :png,
            required(:data) => binary(),
            required(:width) => pos_integer(),
            required(:height) => pos_integer(),
            required(:bits_per_component) => pos_integer(),
            required(:color_space) => image_color_space(),
            optional(:decode_parms) => map(),
            optional(:alpha_data) => binary(),
            optional(:alpha_decode_parms) => map()
          }
  @type image_op :: {:image, number(), number(), number(), number(), pos_integer()}
  @typedoc "A form XObject's name: the atom or string it was defined with, as a string."
  @type xobject_name :: String.t()
  @typedoc """
  A form XObject: its size, which is its `/BBox`, and its operations. `id` is
  the definition order, which names it `/FmN` and orders its object.
  """
  @type form_xobject :: %{
          id: pos_integer(),
          width: number(),
          height: number(),
          operations: [op()]
        }
  @typedoc "A placement: the XObject's name, its origin, and its horizontal and vertical scale."
  @type form_xobject_op ::
          {:form_xobject, xobject_name(), number(), number(), number(), number()}
  @type alpha_op :: {:set_alpha, number(), number()}
  @typedoc """
  A gradient, and the rectangle it fills.

  The shading itself is carried in the operation rather than registered on the
  document, because it needs no object number: `/ExtGState` and `/Shading` are
  plain dictionaries and are written inline into the page's resources.
  """
  @type shading ::
          %{
            required(:type) => :axial | :radial,
            required(:coords) => [number()],
            required(:stops) => [{number(), rgb()}],
            required(:extend) => {boolean(), boolean()}
          }
  @type shading_op :: {:shading, number(), number(), number(), number(), shading()}
  @type begin_marked_content_op :: {:begin_marked_content, String.t(), non_neg_integer()}
  @type end_marked_content_op :: {:end_marked_content}
  @artifact_types [:header, :footer, :watermark, :pagination, :layout, :page, :background]
  @type artifact_type ::
          :header | :footer | :watermark | :pagination | :layout | :page | :background
  @type begin_replacement_text_op :: {:begin_replacement_text, String.t()}
  @type begin_artifact_op :: {:begin_artifact} | {:begin_artifact, artifact_type()}
  @type bookmark :: %{required(:title) => String.t(), required(:page_number) => pos_integer()}
  @type link_target ::
          {:url, String.t()}
          | {:page, pos_integer()}
          | {:file, String.t()}
          | {:file, String.t(), pos_integer()}
          | String.t()
  @type annotation_border :: :none | {number(), number(), number()}
  @type annotation ::
          %{
            required(:id) => pos_integer(),
            required(:type) => :link,
            required(:rect) => {number(), number(), number(), number()},
            required(:target) => link_target(),
            required(:border) => annotation_border(),
            required(:contents) => String.t() | nil,
            required(:new_window) => boolean() | nil
          }
  @type form_field_type :: :text | :checkbox | :choice | :radio | :push_button | :signature
  @typedoc """
  What a push button does when clicked.

  A push button holds no value, so an action is the only reason to have one.
  """
  @type button_action ::
          :reset
          | {:url, String.t()}
          | {:submit, String.t()}
  @typedoc """
  One button within a radio group.

  A radio group is a single field with several on-page widgets, one per choice.
  `export_value` is the value the field takes when that button is the selected
  one, and is what appears in the filled document.

  `annotation_id` is set by Tincture, never by a caller: when `radio_group/4`
  is called inside a `tag/4` scope, each button's widget gets one, and export
  writes the `Form` structure element that owns the widget through it.
  """
  @type radio_widget ::
          %{
            required(:export_value) => String.t(),
            required(:page_number) => pos_integer(),
            required(:rect) => {number(), number(), number(), number()},
            # Internal: the annotation id of this button's widget, when a
            # structure element was open at radio_group/4. Its Form element
            # owns the widget through that id.
            optional(:annotation_id) => pos_integer()
          }
  @typedoc """
  A form field as the document records it, one per field call.

  Built by the field functions from their arguments and options. The keys
  marked internal are set by Tincture, never by a caller: `annotation_id` is
  given to the field's widget when the field is created inside a `tag/4`
  scope, and export writes the `Form` structure element that owns the widget
  through it; a radio group's ids are on its widgets.
  """
  @type form_field ::
          %{
            required(:type) => form_field_type(),
            required(:name) => String.t(),
            required(:page_number) => pos_integer(),
            required(:rect) => {number(), number(), number(), number()},
            required(:value) => String.t() | boolean(),
            required(:flags) => non_neg_integer(),
            required(:font) => String.t(),
            required(:size) => number(),
            required(:border) => annotation_border(),
            optional(:max_length) => pos_integer(),
            optional(:tooltip) => String.t(),
            optional(:options) => [String.t()],
            optional(:widgets) => [radio_widget()],
            optional(:action) => button_action(),
            optional(:label) => String.t(),
            # Set on a text or choice field given full_font: true: its font
            # is embedded whole, for the whole document.
            optional(:full_font) => true,
            # Set on a text or choice field given align: :center or :right;
            # absent means left-aligned.
            optional(:align) => :left | :center | :right,
            # Internal: the annotation id of the field's widget, when a
            # structure element was open at the call. Its Form element owns
            # the widget through that id. A radio group's ids are on its
            # widgets.
            optional(:annotation_id) => pos_integer(),
            # Internal: whether the field was created with no structure
            # element open, which export refuses in a tagged document
            # (:field_outside_structure). Never written.
            optional(:created_outside_structure) => boolean()
          }
  @type op ::
          text_op()
          | text_rotated_op()
          | draw_op()
          | rect_op()
          | circle_op()
          | move_to_op()
          | line_to_op()
          | bezier_op()
          | stroke_op()
          | fill_op()
          | fill_even_odd_op()
          | clip_op()
          | clip_even_odd_op()
          | line_style_op()
          | graphics_state_op()
          | color_op()
          | image_op()
          | alpha_op()
          | shading_op()
          | begin_marked_content_op()
          | begin_artifact_op()
          | begin_replacement_text_op()
          | end_marked_content_op()
          | form_xobject_op()

  @type attachment :: %{
          required(:name) => String.t(),
          required(:data) => binary(),
          required(:mime_type) => String.t(),
          required(:relationship) => :source | :data | :alternative | :supplement | :unspecified,
          required(:description) => String.t() | nil,
          required(:modified) => DateTime.t() | nil,
          optional(:facturx) => %{conformance_level: String.t(), version: String.t()}
        }

  @type t :: %__MODULE__{
          page_size: page_size(),
          page_sizes: %{optional(pos_integer()) => page_size()},
          current_font: font(),
          current_page: pos_integer(),
          pages: %{required(pos_integer()) => [op()]},
          images: %{required(pos_integer()) => image()},
          next_image_id: pos_integer(),
          embedded_fonts: %{optional(String.t()) => embedded_font()},
          structure_tree: [Structure.t()],
          structure_stack: [Structure.t()],
          mcid_counters: %{optional(pos_integer()) => non_neg_integer()},
          language: String.t() | nil,
          pdf_a: {2 | 3, :b | :u | :a} | nil,
          signature: map() | nil,
          bookmarks: [bookmark()],
          annotations: %{required(pos_integer()) => [annotation()]},
          next_annotation_id: pos_integer(),
          form_fields: [form_field()],
          encryption: map() | nil,
          metadata: %{optional(atom()) => String.t()},
          operations: [op()],
          form_xobjects: %{optional(xobject_name()) => form_xobject()},
          current_stream: {:xobject, xobject_name()} | nil,
          attachments: [attachment()]
        }

  defstruct page_size: :a4,
            # The pages that have a size of their own, and not the document's.
            page_sizes: %{},
            current_font: {"Helvetica", 12},
            current_page: 1,
            pages: %{1 => []},
            images: %{},
            next_image_id: 1,
            embedded_fonts: %{},
            structure_tree: [],
            structure_stack: [],
            mcid_counters: %{},
            language: nil,
            pdf_a: nil,
            signature: nil,
            bookmarks: [],
            annotations: %{},
            next_annotation_id: 1,
            form_fields: [],
            encryption: nil,
            metadata: %{},
            operations: [],
            # Form XObjects by name. `current_stream` overrides the current
            # page as the drawing target only inside a form_xobject/5
            # callback; outside one it is nil.
            form_xobjects: %{},
            current_stream: nil,
            # Embedded files, in the order they were attached.
            attachments: []

  @doc false
  @spec page_numbers(t()) :: [pos_integer()]
  def page_numbers(%__MODULE__{} = pdf) do
    pdf.pages
    |> Map.keys()
    |> Enum.sort()
  end

  @doc false
  @spec page_operations(t(), pos_integer()) :: [op()]
  def page_operations(%__MODULE__{} = pdf, page_number)
      when is_integer(page_number) and page_number > 0 do
    stream_operations(pdf, {:page, page_number})
  end

  # A content stream is named by a key: `{:page, n}`, held in `pages`, or
  # `{:xobject, name}`, held in `form_xobjects`.

  @typep stream_key :: {:page, pos_integer()} | {:xobject, xobject_name()}

  @doc false
  @spec stream_operations(t(), stream_key()) :: [op()]
  def stream_operations(%__MODULE__{} = pdf, {:page, page_number})
      when is_integer(page_number) and page_number > 0 do
    Map.get(pdf.pages, page_number, [])
  end

  def stream_operations(%__MODULE__{} = pdf, {:xobject, name}) when is_binary(name) do
    case Map.fetch(pdf.form_xobjects, name) do
      {:ok, xobject} -> xobject.operations
      :error -> []
    end
  end

  # The keys of the streams to be written, in the order they are written:
  # the pages in page order, then the form XObjects in definition order.
  @doc false
  @spec stream_keys(t()) :: [stream_key()]
  def stream_keys(%__MODULE__{} = pdf) do
    Enum.map(page_numbers(pdf), &{:page, &1}) ++
      Enum.map(form_xobject_names(pdf), &{:xobject, &1})
  end

  @doc false
  @spec form_xobject_names(t()) :: [xobject_name()]
  def form_xobject_names(%__MODULE__{} = pdf) do
    pdf.form_xobjects
    |> Enum.sort_by(fn {_name, xobject} -> xobject.id end)
    |> Enum.map(fn {name, _xobject} -> name end)
  end

  @doc false
  @spec size_of_page(t(), pos_integer()) :: page_size()
  def size_of_page(%__MODULE__{} = pdf, page_number),
    do: Map.get(pdf.page_sizes, page_number, pdf.page_size)

  # Gives the current page a size of its own. A form XObject is on no page.
  @doc false
  @spec resize_current_page(t(), page_size()) :: t()
  def resize_current_page(%__MODULE__{current_stream: nil} = pdf, size),
    do: %__MODULE__{pdf | page_sizes: Map.put(pdf.page_sizes, pdf.current_page, size)}

  def resize_current_page(%__MODULE__{} = pdf, _size), do: pdf

  @doc false
  @spec current_stream(t()) :: stream_key()
  def current_stream(%__MODULE__{current_stream: nil} = pdf), do: {:page, pdf.current_page}
  def current_stream(%__MODULE__{current_stream: {:xobject, _name} = key}), do: key

  # The one place operations are written into the document. `operations`
  # mirrors the current stream's, so it is kept in step here.
  defp append_to_stream(%__MODULE__{} = pdf, key, ops),
    do: put_stream(pdf, key, stream_operations(pdf, key) ++ ops)

  defp put_stream(%__MODULE__{} = pdf, key, ops) do
    pdf = if key == current_stream(pdf), do: %__MODULE__{pdf | operations: ops}, else: pdf

    case key do
      {:page, number} ->
        %__MODULE__{pdf | pages: Map.put(pdf.pages, number, ops)}

      {:xobject, name} ->
        xobjects = Map.update!(pdf.form_xobjects, name, &%{&1 | operations: ops})
        %__MODULE__{pdf | form_xobjects: xobjects}
    end
  end

  # The other writer of `operations`: when the current stream changes, the
  # mirror follows it.
  defp sync_operations_mirror(%__MODULE__{} = pdf) do
    %__MODULE__{pdf | operations: stream_operations(pdf, current_stream(pdf))}
  end

  @doc false
  @spec add_page(t()) :: t()
  def add_page(%__MODULE__{} = pdf) do
    refuse_in_form_xobject!(pdf, "Tincture.add_page/1")
    refuse_open_marked_content(pdf, "add_page/1")
    Tincture.PDF.Ops.refuse_unpainted_path(pdf, "Tincture.add_page/1")

    next_page =
      pdf
      |> page_numbers()
      |> List.last()
      |> Kernel.+(1)

    # The page is new, so appending nothing creates its stream empty.
    append_to_stream(%__MODULE__{pdf | current_page: next_page}, {:page, next_page}, [])
  end

  @doc false
  @spec set_page(t(), pos_integer()) :: t()
  def set_page(%__MODULE__{} = pdf, page_number)
      when is_integer(page_number) and page_number > 0 do
    refuse_in_form_xobject!(pdf, "Tincture.set_page/2")

    case Map.fetch(pdf.pages, page_number) do
      {:ok, _ops} ->
        if page_number != pdf.current_page do
          refuse_open_marked_content(pdf, "set_page/2")
          Tincture.PDF.Ops.refuse_unpainted_path(pdf, "Tincture.set_page/2")
        end

        sync_operations_mirror(%__MODULE__{pdf | current_page: page_number})

      :error ->
        raise ArgumentError, "unknown page: #{page_number}"
    end
  end

  # A marked-content sequence has to begin and end in the same content stream,
  # and each page is its own stream. Leaving one open while moving to another
  # page splits it: an unclosed BDC here, a stray EMC there. So the page
  # change is refused.
  defp refuse_open_marked_content(%__MODULE__{} = pdf, function) do
    depth =
      pdf
      |> stream_operations(current_stream(pdf))
      |> Enum.reduce(0, fn
        {:begin_marked_content, _tag, _mcid}, depth -> depth + 1
        {:begin_artifact}, depth -> depth + 1
        {:begin_artifact, _type}, depth -> depth + 1
        {:begin_replacement_text, _text}, depth -> depth + 1
        {:end_marked_content}, depth -> depth - 1
        _op, depth -> depth
      end)

    if depth > 0 do
      raise ArgumentError,
            "Tincture.#{function} was called while #{open_sequence_label(pdf)} is open on " <>
              "page #{pdf.current_page}. Its marked content would begin on one page and end " <>
              "on another, which a content stream cannot hold. Close it before changing page."
    end

    :ok
  end

  defp open_sequence_label(%__MODULE__{} = pdf) do
    open =
      Enum.find(pdf.structure_stack, fn element ->
        match?([_ | _], Structure.content(element)) and
          element |> Structure.content() |> List.last() |> elem(0) == pdf.current_page
      end)

    case open do
      nil -> "an artifact/2 block"
      element -> "tag(:#{element.tag}, ...)"
    end
  end

  @doc false
  @spec append_current_op(t(), op()) :: t()
  def append_current_op(%__MODULE__{} = pdf, op) do
    append_to_stream(pdf, current_stream(pdf), [op])
  end

  # Draws each of `items` with `fun` and appends it all in one step. Appending
  # copies the operations already there, and drawing text searches them for an
  # open path, so a text drawn word by word on the page itself would cost more
  # for each word already on it. With a path open, `fun` draws on the page as it
  # is, and is refused there.
  @doc false
  @spec append_each(t(), [item], (item, t() -> t())) :: t() when item: term()
  def append_each(%__MODULE__{} = pdf, items, fun) do
    key = current_stream(pdf)
    before = stream_operations(pdf, key)

    if Tincture.PDF.Ops.path_open?(before) do
      Enum.reduce(items, pdf, fun)
    else
      {drawn, pdf} =
        Enum.map_reduce(items, pdf, fn item, pdf ->
          pdf = fun.(item, put_stream(pdf, key, []))
          {stream_operations(pdf, key), pdf}
        end)

      put_stream(pdf, key, Enum.concat([before | drawn]))
    end
  end

  ## Form XObjects

  # Inside a form_xobject/5 callback only what the XObject's content needs is
  # allowed: drawing, state, text, images and fonts. Everything else - pages,
  # structure, annotations, fields, bookmarks, document settings, output, and
  # another definition or placement - is refused, by the function the public
  # call reaches, so the layout modules are covered too.

  @doc false
  @spec refuse_in_form_xobject!(t(), String.t()) :: :ok
  def refuse_in_form_xobject!(%__MODULE__{current_stream: nil}, _caller), do: :ok

  def refuse_in_form_xobject!(%__MODULE__{current_stream: {:xobject, name}}, caller) do
    function = caller |> String.split(".") |> List.last()

    raise ArgumentError,
          "#{caller} was called inside the form_xobject/5 callback defining " <>
            "#{inspect(name)}. A form XObject is a content stream with no page, structure " <>
            "or annotations of its own, so only drawing, text, images and fonts are " <>
            "allowed inside it. Call #{function} outside the callback."
  end

  defp field_function(:text), do: "Tincture.text_field/7"
  defp field_function(:checkbox), do: "Tincture.checkbox/6"
  defp field_function(:choice), do: "Tincture.choice_field/7"
  defp field_function(:push_button), do: "Tincture.push_button/7"
  defp field_function(:signature), do: "Tincture.signature_field/7"

  # The callback draws into a stream of its own and starts from a fixed state:
  # no operations, and the default font, whatever the page had set. So the
  # XObject's bytes do not depend on what the page did before the call. The
  # caller's font is handed back to restore on return.
  @doc false
  @spec begin_form_xobject(t(), atom() | String.t(), number(), number()) :: {t(), font()}
  def begin_form_xobject(%__MODULE__{} = pdf, name, width, height) do
    name = normalize_xobject_name!(name, "Tincture.form_xobject/5")

    if Map.has_key?(pdf.form_xobjects, name) do
      raise ArgumentError,
            "Tincture.form_xobject/5 was given #{inspect(name)}, which is already defined. " <>
              "Each form XObject needs its own name."
    end

    xobject = %{
      id: map_size(pdf.form_xobjects) + 1,
      width: width,
      height: height,
      operations: []
    }

    caller_font = pdf.current_font
    default_font = %__MODULE__{}.current_font

    begun =
      sync_operations_mirror(%__MODULE__{
        pdf
        | form_xobjects: Map.put(pdf.form_xobjects, name, xobject),
          current_stream: {:xobject, name},
          current_font: default_font
      })

    {begun, caller_font}
  end

  # Back to the page: the drawing target, the caller's font and the mirror.
  # An XObject is a content stream of its own, so its saves and restores must
  # balance (ISO 32000-1 §8.4.2), and a path left open would never be painted.
  @doc false
  @spec end_form_xobject(t(), font()) :: t()
  def end_form_xobject(%__MODULE__{current_stream: {:xobject, name} = key} = pdf, caller_font) do
    operations = stream_operations(pdf, key)
    refuse_unbalanced_states(operations, name)

    if Tincture.PDF.Ops.path_open?(operations) do
      raise ArgumentError,
            "the Tincture.form_xobject/5 callback defining #{inspect(name)} left a path " <>
              "open. A path that is never painted draws nothing: paint it, or pass a " <>
              "shape its own paint argument, before the callback returns."
    end

    sync_operations_mirror(%__MODULE__{pdf | current_stream: nil, current_font: caller_font})
  end

  defp refuse_unbalanced_states(operations, name) do
    depth =
      Enum.reduce(operations, 0, fn
        :save_state, depth ->
          depth + 1

        :restore_state, 0 ->
          raise ArgumentError,
                "the Tincture.form_xobject/5 callback defining #{inspect(name)} called " <>
                  "restore_state/1 with no save_state/1 open. A form XObject is a content " <>
                  "stream of its own, and its saves and restores must balance within it."

        :restore_state, depth ->
          depth - 1

        _op, depth ->
          depth
      end)

    if depth > 0 do
      raise ArgumentError,
            "the Tincture.form_xobject/5 callback defining #{inspect(name)} left #{depth} " <>
              "save_state/1 without a restore_state/1. A form XObject is a content stream " <>
              "of its own, and its saves and restores must balance within it."
    end

    :ok
  end

  @placement_options [:scale, :width, :height]

  # A placement is one operation, written as `q sx 0 0 sy x y cm /FmN Do Q`.
  @doc false
  @spec place_form_xobject(t(), atom() | String.t(), number(), number(), keyword(), String.t()) ::
          t()
  def place_form_xobject(%__MODULE__{} = pdf, name, x, y, opts, caller) do
    refuse_in_form_xobject!(pdf, caller)
    name = normalize_xobject_name!(name, caller)

    xobject =
      case Map.fetch(pdf.form_xobjects, name) do
        {:ok, xobject} -> xobject
        :error -> refuse_unknown_xobject(pdf, name, caller)
      end

    {scale_x, scale_y} = placement_scale(xobject, opts, caller)

    if Tincture.PDF.Ops.path_open?(stream_operations(pdf, current_stream(pdf))) do
      raise ArgumentError,
            "#{caller} was called with a path open. A placement draws with its own q … Q, " <>
              "which cannot appear while a path is being built. Paint or close the path first."
    end

    append_current_op(pdf, {:form_xobject, name, x, y, scale_x, scale_y})
  end

  @spec refuse_unknown_xobject(t(), xobject_name(), String.t()) :: no_return()
  defp refuse_unknown_xobject(pdf, name, caller) do
    known =
      case form_xobject_names(pdf) do
        [] -> ""
        names -> " Defined form XObjects: #{Enum.map_join(names, ", ", &inspect/1)}."
      end

    raise ArgumentError,
          "#{caller} was given #{inspect(name)}, which is not a defined form XObject. " <>
            "Define it with form_xobject/5 before placing it." <> known
  end

  # One dimension scales uniformly, to keep the aspect ratio; both stretch, as
  # an image does. :scale with a dimension is refused rather than ignored.
  defp placement_scale(xobject, opts, caller) do
    validate_placement_options(opts, caller)

    {scale_x, scale_y} =
      scales(
        xobject,
        Keyword.get(opts, :scale),
        Keyword.get(opts, :width),
        Keyword.get(opts, :height),
        caller
      )

    {integral(scale_x), integral(scale_y)}
  end

  defp validate_placement_options(opts, caller) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError,
            "#{caller} was given options that are not a keyword list: #{inspect(opts)}"
    end

    Enum.each(opts, fn
      {key, value} when key in @placement_options and is_number(value) and value > 0 ->
        :ok

      {key, value} when key in @placement_options ->
        raise ArgumentError,
              "#{caller} was given #{key}: #{inspect(value)}. :scale, :width and :height " <>
                "must be positive numbers."

      {key, _value} ->
        raise ArgumentError,
              "#{caller} was given an unknown option #{inspect(key)}. Known options: " <>
                ":scale, :width, :height."
    end)
  end

  defp scales(_xobject, nil, nil, nil, _caller), do: {1, 1}
  defp scales(_xobject, scale, nil, nil, _caller), do: {scale, scale}

  defp scales(xobject, nil, width, nil, _caller),
    do: {width / xobject.width, width / xobject.width}

  defp scales(xobject, nil, nil, height, _caller),
    do: {height / xobject.height, height / xobject.height}

  defp scales(xobject, nil, width, height, _caller),
    do: {width / xobject.width, height / xobject.height}

  defp scales(_xobject, _scale, width, _height, caller) do
    dimension = if width, do: ":width", else: ":height"

    raise ArgumentError,
          "#{caller} was given both :scale and #{dimension}. Give :scale, or :width " <>
            "and/or :height, not both."
  end

  # A scale equal to an integer is written as that integer: `1`, not `1.0`.
  defp integral(value) when is_float(value) and value == trunc(value), do: trunc(value)
  defp integral(value), do: value

  defp normalize_xobject_name!(name, _caller) when is_binary(name) and name != "", do: name

  defp normalize_xobject_name!(name, _caller)
       when is_atom(name) and name not in [nil, true, false],
       do: Atom.to_string(name)

  defp normalize_xobject_name!(other, caller) do
    raise ArgumentError,
          "#{caller} was given #{inspect(other)} as a form XObject name. A name is an atom " <>
            "or a non-empty string."
  end

  @doc """
  Open a structure element, bracketing whatever is drawn until it is closed.

  Content elements also open a marked-content sequence in the page's content
  stream, which is what ties the drawn operators to this element.
  """
  @spec begin_structure(t(), Structure.tag(), keyword()) :: t()
  def begin_structure(%__MODULE__{} = pdf, tag, opts \\ []) do
    refuse_in_form_xobject!(pdf, "Tincture.tag/4")
    refuse_annotation_owning_tag!(tag)
    name = Structure.tag_name(tag)

    {pdf, mcid} =
      if Structure.content?(tag) do
        {pdf, mcid} = next_mcid(pdf)
        {append_current_op(pdf, {:begin_marked_content, name, mcid}), mcid}
      else
        {pdf, nil}
      end

    element =
      structure_options(
        %{tag: tag, page_number: pdf.current_page, mcid: mcid, kids: []},
        opts,
        size_of_page(pdf, pdf.current_page)
      )

    %__MODULE__{pdf | structure_stack: [element | pdf.structure_stack]}
  end

  # Opens the element that was closed last beside this place again, for content
  # that goes on elsewhere: a paragraph in the next column, or on the next page.
  @doc false
  @spec continue_structure(t()) :: t()
  def continue_structure(%__MODULE__{} = pdf) do
    refuse_in_form_xobject!(pdf, "Tincture.tag/4")
    {element, pdf} = take_last_element(pdf)

    {pdf, element} =
      if Structure.content?(element.tag) do
        {pdf, mcid} = next_mcid(pdf)
        piece = {pdf.current_page, mcid}

        {append_current_op(pdf, {:begin_marked_content, Structure.tag_name(element.tag), mcid}),
         Map.update(element, :continued, [piece], &[piece | &1])}
      else
        {pdf, element}
      end

    # Kids are reversed while an element is open.
    element = %{element | kids: Enum.reverse(element.kids)}
    %__MODULE__{pdf | structure_stack: [element | pdf.structure_stack]}
  end

  defp take_last_element(%__MODULE__{structure_stack: []} = pdf) do
    {element, tree} = List.pop_at(pdf.structure_tree, -1)
    {element, %__MODULE__{pdf | structure_tree: tree}}
  end

  defp take_last_element(%__MODULE__{structure_stack: [parent | ancestors]} = pdf) do
    [element | kids] = parent.kids
    {element, %__MODULE__{pdf | structure_stack: [%{parent | kids: kids} | ancestors]}}
  end

  # A Form element owns one widget and nothing else, and each form field call
  # creates its own; one opened by the caller would have no widget to own.
  defp refuse_annotation_owning_tag!(tag) do
    if Structure.annotation_owning?(tag) do
      raise ArgumentError,
            "tag/4 cannot open #{inspect(tag)}: each form field call creates a :form " <>
              "element for each of its widgets, inside the element open at the call. " <>
              "Create the field inside the element that describes it, such as the :p " <>
              "holding its label"
    end
  end

  defp structure_options(%{tag: tag} = element, opts, page_size) do
    element
    |> put_structure_option(:alt, Keyword.get(opts, :alt))
    |> put_structure_option(:actual_text, Keyword.get(opts, :actual_text))
    |> put_structure_option(:lang, Keyword.get(opts, :lang))
    |> put_structure_option(:title, Keyword.get(opts, :title))
    |> put_structure_option(:scope, normalize_scope(tag, Keyword.get(opts, :scope)))
    |> put_structure_option(:id, normalize_structure_id(Keyword.get(opts, :id)))
    |> put_structure_option(:bbox, normalize_bbox(tag, Keyword.get(opts, :bbox), page_size))
  end

  @doc """
  Open an artifact: content that is decoration rather than meaning.

  Rules, borders, background shading and repeating page furniture carry no
  information a reader needs. In a tagged document every operator must be
  either tagged or marked as an artifact — content that is neither breaks
  PDF/UA-1 (veraPDF rule 7.1-3), and is read out as stray noise.

  An artifact has no structure element and no marked-content id; it exists only
  to say "skip this". `type` says what it is, as `Tincture.artifact/3`
  describes; `nil` leaves it out.
  """
  @spec begin_artifact(t()) :: t()
  @spec begin_artifact(t(), artifact_type() | nil) :: t()
  def begin_artifact(%__MODULE__{} = pdf, type \\ nil) do
    refuse_in_form_xobject!(pdf, "Tincture.artifact/2")

    case type do
      nil ->
        append_current_op(pdf, {:begin_artifact})

      type when type in @artifact_types ->
        append_current_op(pdf, {:begin_artifact, type})

      other ->
        raise ArgumentError,
              "unknown artifact type #{inspect(other)}. Known types: " <>
                Enum.map_join(@artifact_types, ", ", &inspect/1)
    end
  end

  # Draws with `fun` what is to be read as `text`: a span with replacement text
  # (ISO 32000-1, 14.9.4), inside the marked content of the open element, whose
  # content it stays. Where no such element is open, `fun` draws and no more.
  @doc false
  @spec with_replacement_text(t(), String.t(), (t() -> t())) :: t()
  def with_replacement_text(%__MODULE__{} = pdf, text, fun) do
    if tagged_content_open?(pdf) do
      pdf
      |> append_current_op({:begin_replacement_text, text})
      |> fun.()
      |> append_current_op({:end_marked_content})
    else
      fun.(pdf)
    end
  end

  @doc false
  @spec tagged_content_open?(t()) :: boolean()
  def tagged_content_open?(%__MODULE__{structure_stack: stack}),
    do: Enum.any?(stack, &(&1.mcid != nil))

  @doc """
  Close the innermost open artifact.
  """
  @spec end_artifact(t()) :: t()
  def end_artifact(%__MODULE__{} = pdf) do
    refuse_in_form_xobject!(pdf, "Tincture.PDF.end_artifact/1")
    append_current_op(pdf, {:end_marked_content})
  end

  @doc """
  Close the innermost open structure element.
  """
  @spec end_structure(t()) :: t()
  def end_structure(%__MODULE__{structure_stack: []} = pdf) do
    refuse_in_form_xobject!(pdf, "Tincture.PDF.end_structure/1")
    raise ArgumentError, "no structure element is open"
  end

  def end_structure(%__MODULE__{structure_stack: [element | rest]} = pdf) do
    refuse_in_form_xobject!(pdf, "Tincture.PDF.end_structure/1")
    element = resolve_figure_bbox(element, pdf)

    pdf =
      if Structure.content?(element.tag) do
        append_current_op(pdf, {:end_marked_content})
      else
        pdf
      end

    # Kids accumulate reversed, since each is prepended as it closes.
    element = %{element | kids: Enum.reverse(element.kids)}

    case rest do
      [] ->
        %__MODULE__{pdf | structure_stack: [], structure_tree: pdf.structure_tree ++ [element]}

      [parent | ancestors] ->
        parent = %{parent | kids: [element | parent.kids]}
        %__MODULE__{pdf | structure_stack: [parent | ancestors]}
    end
  end

  @doc """
  Set the document's natural language, as a BCP 47 tag such as `"en-GB"`.

  Required for a document to be accessible: without it a screen reader has to
  guess which language to pronounce the text as.
  """
  @spec set_language(t(), String.t()) :: t()
  def set_language(%__MODULE__{} = pdf, language) when is_binary(language) and language != "" do
    refuse_in_form_xobject!(pdf, "Tincture.set_language/2")
    %__MODULE__{pdf | language: language}
  end

  def set_language(%__MODULE__{} = pdf, other) do
    refuse_in_form_xobject!(pdf, "Tincture.set_language/2")
    raise ArgumentError, "language must be a non-empty string, got: #{inspect(other)}"
  end

  @doc false
  @spec attach_file(t(), String.t(), binary(), keyword(), String.t()) :: t()
  def attach_file(%__MODULE__{} = pdf, name, data, opts, caller) do
    refuse_in_form_xobject!(pdf, caller)
    put_attachment(pdf, Attachment.new(name, data, opts, caller), caller)
  end

  @doc false
  @spec attach_facturx(t(), binary(), keyword(), String.t()) :: t()
  def attach_facturx(%__MODULE__{} = pdf, xml, opts, caller) do
    refuse_in_form_xobject!(pdf, caller)
    put_attachment(pdf, Facturx.attachment(xml, opts, caller), caller)
  end

  defp put_attachment(%__MODULE__{} = pdf, %{name: name} = attachment, caller) do
    # The name is the key a reader finds the file by.
    if Enum.any?(pdf.attachments, &(&1.name == name)) do
      raise ArgumentError, "#{caller}: a file named #{inspect(name)} is already attached"
    end

    attachments = pdf.attachments ++ [attachment]
    Facturx.refuse_second_invoice!(attachments, caller)
    %__MODULE__{pdf | attachments: attachments}
  end

  @doc """
  Declare a PDF/A conformance level, adding what archival validity requires.

  Sets an sRGB output intent, a `/Metadata` stream carrying the PDF/A
  identification, and a file identifier.
  """
  @spec set_pdf_a(t(), atom()) :: t()
  def set_pdf_a(%__MODULE__{} = pdf, level) do
    refuse_in_form_xobject!(pdf, "Tincture.set_pdf_a/2")
    %__MODULE__{pdf | pdf_a: normalize_pdf_a_level(level)}
  end

  defp normalize_pdf_a_level(:a2b), do: {2, :b}
  defp normalize_pdf_a_level(:a2u), do: {2, :u}
  defp normalize_pdf_a_level(:a2a), do: {2, :a}
  defp normalize_pdf_a_level(:a3b), do: {3, :b}
  defp normalize_pdf_a_level(:a3u), do: {3, :u}
  defp normalize_pdf_a_level(:a3a), do: {3, :a}

  defp normalize_pdf_a_level(other) do
    raise ArgumentError,
          "unknown PDF/A level: #{inspect(other)}. " <>
            "Expected one of :a2b, :a2u, :a2a, :a3b, :a3u, :a3a."
  end

  @doc """
  Record the intent to sign a signature field.

  The signature itself cannot be computed here: it covers the finished file,
  so it is applied during `Tincture.export/2`.

  Calling this on an encrypted document raises `ArgumentError`.
  """
  @spec set_signature(t(), String.t(), keyword()) :: t()
  # credo:disable-for-next-line Credo.Check.Refactor.ABCSize
  def set_signature(%__MODULE__{} = pdf, field_name, opts) when is_binary(field_name) do
    refuse_in_form_xobject!(pdf, "Tincture.PDF.set_signature/3")
    refuse_signing_encrypted!(pdf, "Tincture.PDF.set_signature/3")
    field = Enum.find(pdf.form_fields, &(&1.name == field_name and &1.type == :signature))

    unless field do
      names =
        pdf.form_fields
        |> Enum.filter(&(&1.type == :signature))
        |> Enum.map_join(", ", &inspect(&1.name))

      raise ArgumentError,
            "no signature field named #{inspect(field_name)}. " <>
              if(names == "",
                do: "Add one with signature_field/7 before signing.",
                else: "Known signature fields: #{names}."
              )
    end

    if pdf.signature do
      raise ArgumentError,
            "this document is already being signed as #{inspect(pdf.signature.field_name)}. " <>
              "Signing more than one field needs incremental updates, which Tincture " <>
              "does not yet produce."
    end

    signature = %{
      field_name: field_name,
      private_key: Keyword.fetch!(opts, :private_key),
      certificate: Keyword.fetch!(opts, :certificate),
      chain: Keyword.get(opts, :chain, []),
      digest: normalize_digest(Keyword.get(opts, :digest, :sha256)),
      signing_time: Keyword.get_lazy(opts, :signing_time, fn -> DateTime.utc_now() end),
      reserved_bytes: Keyword.get(opts, :reserved_bytes, Sign.default_reserved_bytes()),
      name: Keyword.get(opts, :name),
      reason: Keyword.get(opts, :reason),
      location: Keyword.get(opts, :location),
      contact: Keyword.get(opts, :contact)
    }

    %__MODULE__{pdf | signature: signature}
  end

  # A signed document cannot be encrypted, in either order. The encryptor
  # encrypts the signature's reserved /Contents before the signature is
  # computed, so export could never find the space it reserved. Each call that
  # would combine the two refuses at once, naming itself.

  @doc false
  @spec refuse_signing_encrypted!(t(), String.t()) :: :ok
  def refuse_signing_encrypted!(%__MODULE__{encryption: nil}, _caller), do: :ok

  def refuse_signing_encrypted!(%__MODULE__{}, caller) do
    raise ArgumentError,
          "#{caller} was called on a document that is encrypted. Tincture cannot sign " <>
            "an encrypted document: sign it without encryption, or encrypt it without " <>
            "a signature."
  end

  @doc false
  @spec refuse_encrypting_signed!(t(), String.t()) :: :ok
  def refuse_encrypting_signed!(%__MODULE__{signature: nil}, _caller), do: :ok

  def refuse_encrypting_signed!(%__MODULE__{}, caller) do
    raise ArgumentError,
          "#{caller} was called on a document that is signed. Tincture cannot encrypt " <>
            "a signed document: encrypt it without a signature, or sign it without " <>
            "encryption."
  end

  defp normalize_digest(digest) when digest in [:sha256, :sha384, :sha512], do: digest

  defp normalize_digest(other),
    do:
      raise(
        ArgumentError,
        "digest must be :sha256, :sha384 or :sha512, got: #{inspect(other)}"
      )

  @doc """
  Whether this document carries logical structure.
  """
  @spec tagged?(t()) :: boolean()
  def tagged?(%__MODULE__{structure_tree: tree}), do: tree != []

  defp next_mcid(%__MODULE__{} = pdf) do
    page = pdf.current_page
    mcid = Map.get(pdf.mcid_counters, page, 0)
    {%__MODULE__{pdf | mcid_counters: Map.put(pdf.mcid_counters, page, mcid + 1)}, mcid}
  end

  defp put_structure_option(element, _key, nil), do: element
  defp put_structure_option(element, key, value), do: Map.put(element, key, value)

  # A figure's bounding box is computed when it closes, from what was drawn
  # inside it, unless the caller gave one. Run before the closing EMC is
  # appended, so the figure's marked content is still open in the page's ops.
  # A figure always closes on the page it opened on: :figure is a content tag,
  # and a page change with one open raises.
  defp resolve_figure_bbox(%{tag: :figure, bbox: _explicit} = element, _pdf), do: element

  defp resolve_figure_bbox(%{tag: :figure, mcid: mcid} = element, %__MODULE__{} = pdf) do
    measure = fn font_name, size, text -> TextExtent.extent(pdf, font_name, size, text) end

    size_of = fn name ->
      xobject = Map.fetch!(pdf.form_xobjects, name)
      {xobject.width, xobject.height}
    end

    operations = stream_operations(pdf, {:page, element.page_number})

    case FigureBounds.compute(operations, mcid, measure, size_of) do
      {:ok, bbox} ->
        Map.put(element, :bbox, bbox)

      # Nothing drawn means nothing to bound, so the figure is refused.
      :no_content ->
        raise ArgumentError,
              "Tincture.tag(:figure, ...) #{figure_label(element)} on page " <>
                "#{element.page_number} draws nothing, so it has no bounding box. Draw its " <>
                "content inside the tag, or pass bbox: {left, bottom, right, top}."
    end
  end

  defp resolve_figure_bbox(element, _pdf), do: element

  defp figure_label(element) do
    case Map.get(element, :alt) do
      alt when is_binary(alt) and alt != "" -> "with alt text #{inspect(alt)}"
      _no_alt -> "with no alt text"
    end
  end

  # A :bbox that cannot be used is refused: four numbers, ordered, within the
  # page, and only on :figure.
  defp normalize_bbox(_tag, nil, _page_size), do: nil

  defp normalize_bbox(:figure, bbox, page_size) do
    case bbox_problem(bbox, Page.media_box(page_size)) do
      nil -> bbox
      problem -> refuse_bbox(problem)
    end
  end

  defp normalize_bbox(tag, _bbox, _page_size) do
    refuse_bbox(":bbox is only used on :figure, and was given on #{inspect(tag)}")
  end

  defp bbox_problem(bbox, media_box) do
    cond do
      not four_numbers?(bbox) ->
        ":bbox must be {left, bottom, right, top}, four numbers, got: #{inspect(bbox)}"

      not ordered?(bbox) ->
        ":bbox must have left < right and bottom < top, got: #{inspect(bbox)}"

      not within?(bbox, media_box) ->
        {width, height} = media_box
        ":bbox #{inspect(bbox)} lies outside the page's MediaBox [0 0 #{width} #{height}]"

      true ->
        nil
    end
  end

  defp four_numbers?(bbox) when is_tuple(bbox) and tuple_size(bbox) == 4,
    do: bbox |> Tuple.to_list() |> Enum.all?(&is_number/1)

  defp four_numbers?(_other), do: false

  defp ordered?({left, bottom, right, top}), do: left < right and bottom < top

  defp within?({left, bottom, right, top}, {width, height}),
    do: left >= 0 and bottom >= 0 and right <= width and top <= height

  @spec refuse_bbox(String.t()) :: no_return()
  defp refuse_bbox(problem) do
    raise ArgumentError,
          "Tincture.tag/4: #{problem}. Pass bbox: {left, bottom, right, top}, four numbers " <>
            "within the page with left < right and bottom < top, and only on :figure."
  end

  defp normalize_scope(_tag, nil), do: nil

  defp normalize_scope(:th, scope) when scope in [:row, :column, :both], do: scope

  defp normalize_scope(:th, other),
    do:
      raise(
        ArgumentError,
        ":scope must be :row, :column or :both, got: #{inspect(other)}"
      )

  defp normalize_scope(tag, _scope),
    do: raise(ArgumentError, ":scope only applies to a :th element, not #{inspect(tag)}")

  @doc false
  @spec register_image(t(), image()) :: {t(), pos_integer()}
  def register_image(%__MODULE__{} = pdf, image) when is_map(image) do
    image_id = pdf.next_image_id
    images = Map.put(pdf.images, image_id, image)
    {%__MODULE__{pdf | images: images, next_image_id: image_id + 1}, image_id}
  end

  @doc false
  @spec register_ttf_font(t(), String.t(), Path.t()) :: t()
  def register_ttf_font(%__MODULE__{} = pdf, font_name, path)
      when is_binary(font_name) and byte_size(font_name) > 0 and is_binary(path) and
             byte_size(path) > 0 do
    register_ttf_font(pdf, font_name, path, [])
  end

  @doc false
  @spec register_ttf_font(t(), String.t(), Path.t(), [embedded_font_option()]) :: t()
  def register_ttf_font(%__MODULE__{} = pdf, font_name, path, opts)
      when is_binary(font_name) and byte_size(font_name) > 0 and is_binary(path) and
             byte_size(path) > 0 and is_list(opts) do
    register_embedded_font(pdf, font_name, path, :ttf, "TTF", opts)
  end

  @doc false
  @spec register_otf_font(t(), String.t(), Path.t()) :: t()
  def register_otf_font(%__MODULE__{} = pdf, font_name, path)
      when is_binary(font_name) and byte_size(font_name) > 0 and is_binary(path) and
             byte_size(path) > 0 do
    register_otf_font(pdf, font_name, path, [])
  end

  @doc false
  @spec register_otf_font(t(), String.t(), Path.t(), [embedded_font_option()]) :: t()
  def register_otf_font(%__MODULE__{} = pdf, font_name, path, opts)
      when is_binary(font_name) and byte_size(font_name) > 0 and is_binary(path) and
             byte_size(path) > 0 and is_list(opts) do
    register_embedded_font(pdf, font_name, path, :otf, "OTF", opts)
  end

  defp register_embedded_font(%__MODULE__{} = pdf, font_name, path, format, format_label, opts) do
    subset = normalize_subset_option(Keyword.get(opts, :subset, :used_text))

    enforce_embedding_permissions =
      normalize_embedding_permissions_option(
        Keyword.get(opts, :enforce_embedding_permissions, false)
      )

    case File.read(path) do
      {:ok, data} ->
        case parse_embedded_font_metadata(format, data) do
          {:ok, metadata} ->
            refuse_unreadable_cmap!(metadata, data, path)
            refuse_missing_cff!(format, data, path)

            warn_embedding_permissions_if_needed(
              metadata,
              subset,
              enforce_embedding_permissions,
              format_label,
              path
            )

            enforce_embedding_permissions!(
              metadata,
              subset,
              enforce_embedding_permissions,
              format_label,
              path
            )

            embedded_font =
              %{format: format, name: font_name, data: data, subset: subset}
              |> Map.merge(metadata)

            %__MODULE__{
              pdf
              | embedded_fonts: Map.put(pdf.embedded_fonts, font_name, embedded_font)
            }

          :error ->
            raise ArgumentError, "invalid #{format_label} file: #{path}"
        end

      {:error, _reason} ->
        raise ArgumentError, "unable to read #{format_label} file: #{path}"
    end
  end

  defp parse_embedded_font_metadata(:ttf, data) do
    with true <- ttf_signature?(data),
         {:ok, ttf_metrics} <- TTF.parse_basic_tables(data) do
      {:ok, %{ttf_metrics: with_widths_by_id(ttf_metrics)}}
    else
      _ -> :error
    end
  end

  defp parse_embedded_font_metadata(:otf, <<"OTTO", _::binary>> = data) do
    case TTF.parse_basic_tables(data) do
      {:ok, ttf_metrics} -> {:ok, %{ttf_metrics: with_widths_by_id(ttf_metrics)}}
      :error -> {:ok, %{}}
    end
  end

  defp parse_embedded_font_metadata(:otf, _data), do: :error

  # The widths a second time, as a tuple, for `Tincture.Font.Context` to look up
  # by glyph ID. `advance_widths` stays a list, as its published type says.
  defp with_widths_by_id(%{advance_widths: widths} = ttf_metrics),
    do: Map.put(ttf_metrics, :advance_widths_by_id, List.to_tuple(widths))

  # A font with no cmap data the library reads cannot draw any character
  # correctly: glyphs are chosen as glyph = code, and widths with them. So it
  # is refused before it is registered, whatever text would use it.
  defp refuse_unreadable_cmap!(%{ttf_metrics: %{cmap_by_code: cmap}}, _data, _path)
       when map_size(cmap) > 0,
       do: :ok

  defp refuse_unreadable_cmap!(%{ttf_metrics: _ttf_metrics}, data, path) do
    raise ArgumentError,
          "font file #{inspect(path)} has no character map (cmap) that Tincture can " <>
            "read, so no character could be drawn with its glyphs: " <>
            cmap_empty_reason_text(TTF.cmap_empty_reason(data)) <>
            ". Use a TrueType or OpenType font with a Unicode cmap subtable " <>
            "(format 4 or 12)."
  end

  defp refuse_unreadable_cmap!(_metadata, _data, path) do
    raise ArgumentError,
          "font file #{inspect(path)} is not a readable OpenType font: " <>
            "its tables could not be parsed."
  end

  # A /FontFile3 of subtype OpenType must hold a "CFF " or a "glyf" table (ISO
  # 32000-1, Table 126), so there is no way to embed the outlines of a CFF2
  # font.
  defp refuse_missing_cff!(:ttf, _data, _path), do: :ok

  defp refuse_missing_cff!(:otf, data, path) do
    tables = TTF.table_tags(data)

    cond do
      "CFF " in tables ->
        :ok

      "CFF2" in tables ->
        raise ArgumentError,
              "font file #{inspect(path)} is a variable (CFF2) font, which PDF cannot embed. " <>
                "Register a static .otf or .ttf font of the same family instead."

      true ->
        raise ArgumentError,
              "font file #{inspect(path)} has no CFF table, so it has no outlines that " <>
                "an .otf font can be embedded with. Register a static .otf or .ttf font of " <>
                "the same family instead."
    end
  end

  defp cmap_empty_reason_text(:no_table), do: "it has no cmap table"
  defp cmap_empty_reason_text(:header), do: "its cmap table header could not be parsed"

  defp cmap_empty_reason_text(:no_supported_subtable),
    do: "none of its cmap subtables is in a format Tincture reads (0, 2, 4, 6, 8, 10, 12 or 13)"

  defp cmap_empty_reason_text(:maps_nothing), do: "its cmap subtable maps no character"

  defp ttf_signature?(<<0, 1, 0, 0, _::binary>>), do: true
  defp ttf_signature?(<<"true", _::binary>>), do: true
  defp ttf_signature?(<<"typ1", _::binary>>), do: true
  defp ttf_signature?(_data), do: false

  defp normalize_subset_option(:none), do: :none
  defp normalize_subset_option(:ascii_basic), do: :ascii_basic
  defp normalize_subset_option(:used_text), do: :used_text

  defp normalize_subset_option(_other),
    do: raise(ArgumentError, "subset must be :none, :ascii_basic, or :used_text")

  defp normalize_embedding_permissions_option(value) when is_boolean(value), do: value

  defp normalize_embedding_permissions_option(_other),
    do: raise(ArgumentError, "enforce_embedding_permissions must be a boolean")

  defp warn_embedding_permissions_if_needed(
         _metadata,
         _subset,
         true,
         _format_label,
         _path
       ),
       do: :ok

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp warn_embedding_permissions_if_needed(metadata, subset, false, format_label, path) do
    case Map.get(metadata, :ttf_metrics) do
      %{os2_fs_type: fs_type} = metrics when is_integer(fs_type) and fs_type >= 0 ->
        case fs_type_restrictions(fs_type, Map.get(metrics, :os2_version), subset) do
          [] ->
            :ok

          [:restricted] ->
            Logger.warning(
              "embedded font has restrictive OS/2 fsType (#{fs_type}) for #{format_label} file: #{path}; pass enforce_embedding_permissions: true to reject this font"
            )

          [:bitmap_only] ->
            Logger.warning(
              "embedded font is bitmap-only via OS/2 fsType (#{fs_type}) for #{format_label} file: #{path}; pass enforce_embedding_permissions: true to reject this font"
            )

          [:no_subsetting] ->
            Logger.warning(
              "embedded font disallows subsetting via OS/2 fsType (#{fs_type}) for #{format_label} file: #{path}; pass enforce_embedding_permissions: true to reject this font"
            )

          restrictions ->
            Logger.warning(
              "embedded font has OS/2 fsType (#{fs_type}) restrictions (#{format_fs_type_restrictions(restrictions)}) for #{format_label} file: #{path}; pass enforce_embedding_permissions: true to reject this font"
            )
        end

      _ ->
        :ok
    end
  end

  defp enforce_embedding_permissions!(
         _metadata,
         _subset,
         false,
         _format_label,
         _path
       ),
       do: :ok

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp enforce_embedding_permissions!(metadata, subset, true, format_label, path) do
    case Map.get(metadata, :ttf_metrics) do
      %{os2_fs_type: fs_type} = metrics when is_integer(fs_type) and fs_type >= 0 ->
        case fs_type_restrictions(fs_type, Map.get(metrics, :os2_version), subset) do
          [] ->
            :ok

          [:restricted] ->
            raise(
              ArgumentError,
              "font embedding restricted by OS/2 fsType (#{fs_type}) for #{format_label} file: #{path}"
            )

          [:bitmap_only] ->
            raise(
              ArgumentError,
              "font allows bitmap embedding only via OS/2 fsType (#{fs_type}) for #{format_label} file: #{path}"
            )

          [:no_subsetting] ->
            raise(
              ArgumentError,
              "font disallows subsetting via OS/2 fsType (#{fs_type}) for #{format_label} file: #{path}"
            )

          restrictions ->
            raise(
              ArgumentError,
              "font has OS/2 fsType (#{fs_type}) restrictions (#{format_fs_type_restrictions(restrictions)}) for #{format_label} file: #{path}"
            )
        end

      _ ->
        :ok
    end
  end

  # Restricted License is the permission the sub-field grants, read by
  # EmbeddingPermission, not bit 1 alone: a version 0-2 font combining bits 1
  # and 3 is Editable.
  defp fs_type_restrictions(fs_type, os2_version, subset)
       when is_integer(fs_type) and is_atom(subset) do
    restricted? = EmbeddingPermission.permission(fs_type, os2_version) == :restricted

    []
    |> maybe_add_fs_type_restriction(restricted?, :restricted)
    |> maybe_add_fs_type_restriction(Bitwise.band(fs_type, 0x0200) != 0, :bitmap_only)
    |> maybe_add_fs_type_restriction(
      subset != :none and Bitwise.band(fs_type, 0x0100) != 0,
      :no_subsetting
    )
  end

  defp maybe_add_fs_type_restriction(restrictions, true, restriction),
    do: restrictions ++ [restriction]

  defp maybe_add_fs_type_restriction(restrictions, false, _restriction), do: restrictions

  defp format_fs_type_restrictions(restrictions) when is_list(restrictions) do
    Enum.map_join(restrictions, ", ", &fs_type_restriction_label/1)
  end

  defp fs_type_restriction_label(:restricted), do: "embedding restricted"
  defp fs_type_restriction_label(:bitmap_only), do: "bitmap embedding only"
  defp fs_type_restriction_label(:no_subsetting), do: "disallows subsetting"

  @doc false
  @spec add_bookmark(t(), String.t(), pos_integer()) :: t()
  def add_bookmark(%__MODULE__{} = pdf, title, page_number)
      when is_binary(title) and byte_size(title) > 0 and is_integer(page_number) and
             page_number > 0 do
    refuse_in_form_xobject!(pdf, "Tincture.add_bookmark/3")

    if Map.has_key?(pdf.pages, page_number) do
      bookmark = %{title: title, page_number: page_number}
      %__MODULE__{pdf | bookmarks: pdf.bookmarks ++ [bookmark]}
    else
      raise ArgumentError, "unknown page: #{page_number}"
    end
  end

  @doc false
  @spec page_annotations(t(), pos_integer()) :: [annotation()]
  def page_annotations(%__MODULE__{} = pdf, page_number)
      when is_integer(page_number) and page_number > 0 do
    Map.get(pdf.annotations, page_number, [])
  end

  @doc false
  @spec add_link(t(), {number(), number(), number(), number()}, link_target(), keyword()) :: t()
  # credo:disable-for-next-line Credo.Check.Refactor.ABCSize
  def add_link(%__MODULE__{} = pdf, {x1, y1, x2, y2}, target, opts \\ [])
      when is_number(x1) and is_number(y1) and is_number(x2) and is_number(y2) and is_list(opts) do
    refuse_in_form_xobject!(pdf, "Tincture.PDF.add_link/4")
    id = pdf.next_annotation_id

    annotation = %{
      id: id,
      type: :link,
      # PDF requires the rectangle in lower-left / upper-right order, so
      # normalise rather than emitting a rect a viewer would treat as empty.
      rect: {min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2)},
      target: normalize_link_target(pdf, target),
      border: normalize_annotation_border(Keyword.get(opts, :border, :none)),
      contents: normalize_link_contents(Keyword.get(opts, :contents)),
      new_window: normalize_new_window(Keyword.get(opts, :new_window))
    }

    page_number = Keyword.get(opts, :page, pdf.current_page)

    unless Map.has_key?(pdf.pages, page_number) do
      raise ArgumentError, "unknown page: #{page_number}"
    end

    existing = page_annotations(pdf, page_number)
    annotations = Map.put(pdf.annotations, page_number, existing ++ [annotation])

    %__MODULE__{pdf | annotations: annotations, next_annotation_id: id + 1}
    |> associate_annotation(id)
  end

  # A link annotation created inside a tag scope belongs to the element that
  # encloses it. PDF/UA requires every link annotation to be reachable from the
  # structure tree, and a separate call to attach one would leave every
  # existing call site non-conformant - opt-in is the wrong default for a rule
  # the format requires.
  defp associate_annotation(%__MODULE__{structure_stack: []} = pdf, _id), do: pdf

  defp associate_annotation(%__MODULE__{structure_stack: [element | rest]} = pdf, id) do
    element = Map.update(element, :annotation_ids, [id], &(&1 ++ [id]))
    %__MODULE__{pdf | structure_stack: [element | rest]}
  end

  defp normalize_link_target(%__MODULE__{}, {:url, url})
       when is_binary(url) and byte_size(url) > 0 do
    {:url, url}
  end

  # Deliberately not checked against the existing pages here: linking forward to
  # a page you have not added yet is the common case (a table of contents is
  # written before the pages it points at). The reference is resolved at export,
  # once every page exists.
  defp normalize_link_target(%__MODULE__{}, {:page, page_number})
       when is_integer(page_number) and page_number > 0 do
    {:page, page_number}
  end

  # A file target resolves nothing, ever - Tincture never reads the document it
  # points at - so unlike {:page, n}, everything checkable is checked now.
  # Nothing downstream will catch a mistake here.
  defp normalize_link_target(%__MODULE__{}, {:file, path}) when is_binary(path) do
    {:file, normalize_link_path(path)}
  end

  defp normalize_link_target(%__MODULE__{}, {:file, path, page_number})
       when is_binary(path) and is_integer(page_number) and page_number > 0 do
    {:file, normalize_link_path(path), page_number}
  end

  defp normalize_link_target(%__MODULE__{}, {:file, path, page_number}) when is_binary(path) do
    raise ArgumentError,
          "a remote link's page must be a positive integer, counting from 1, got: " <>
            "#{inspect(page_number)}. Tincture cannot read the target document, so this " <>
            "is the only check there will ever be"
  end

  defp normalize_link_target(%__MODULE__{} = pdf, url) when is_binary(url) do
    normalize_link_target(pdf, {:url, url})
  end

  defp normalize_link_target(%__MODULE__{}, other) do
    raise ArgumentError,
          "link target must be a URL string, {:url, url}, {:page, page_number}, " <>
            "{:file, path} or {:file, path, page_number}, got: " <> inspect(other)
  end

  # A path that works on the author's machine and silently fails on the
  # reader's is the failure mode worth designing out, so this is strict about
  # everything except the separator.
  defp normalize_link_path(path) do
    path
    |> reject_blank_path()
    |> reject_absolute_path()
    |> reject_non_ascii_path()
    # The one silent transformation, and it earns its place: a PDF file
    # specification uses forward slashes regardless of the platform that wrote
    # it, and a backslash reaches the reader as a literal character.
    |> String.replace("\\", "/")
  end

  defp reject_blank_path(path) do
    if String.trim(path) == "" do
      raise ArgumentError, "a remote link needs a path to the target document"
    end

    path
  end

  defp reject_absolute_path(path) do
    if String.starts_with?(path, "/") or String.starts_with?(path, "\\") or
         Regex.match?(~r/^[A-Za-z]:/, path) do
      raise ArgumentError,
            "a remote link's path must be relative to the document that carries it, got: " <>
              "#{inspect(path)}. An absolute path names a location on the machine that " <>
              "wrote the file, and will not resolve on the reader's"
    end

    path
  end

  defp reject_non_ascii_path(path) do
    if String.to_charlist(path) |> Enum.any?(&(&1 > 127)) do
      raise ArgumentError,
            "a remote link's path must be ASCII, got: #{inspect(path)}. The string form of " <>
              "a PDF file specification cannot carry anything else portably, and the " <>
              "/Filespec dictionary that could is not implemented"
    end

    path
  end

  # A genuine tri-state. true and false both write /NewWindow; omitting the
  # option omits the key, which is a different instruction - it leaves the
  # choice to the reader's own preference rather than overriding it.
  defp normalize_new_window(nil), do: nil
  defp normalize_new_window(value) when is_boolean(value), do: value

  defp normalize_new_window(other) do
    raise ArgumentError,
          "link :new_window must be true or false, got: #{inspect(other)}. Omit the option " <>
            "to leave the choice to the reader's viewer"
  end

  # An explicit /ID, for a caller who needs to reference an element from
  # outside the document. Generated automatically otherwise, since /ID is a
  # machine identifier with no semantic content - unlike a link's :contents,
  # which is human-meaningful and so cannot be invented.
  defp normalize_structure_id(nil), do: nil

  defp normalize_structure_id(id) when is_binary(id) do
    if String.trim(id) == "" do
      raise ArgumentError, "structure :id must not be blank"
    end

    id
  end

  defp normalize_structure_id(other) do
    raise ArgumentError, "structure :id must be a string, got: #{inspect(other)}"
  end

  defp normalize_link_contents(nil), do: nil

  defp normalize_link_contents(contents) when is_binary(contents) do
    if String.trim(contents) == "" do
      raise ArgumentError,
            "link :contents is an alternate description, so a blank string is not one. " <>
              "Say where the link goes, or omit the option"
    end

    contents
  end

  # Resolved in text_link/6, which is the only caller that knows the text.
  # Reaching here means it was passed to link/7, which does not.
  defp normalize_link_contents(:text) do
    raise ArgumentError,
          "contents: :text is only available on text_link/6, which has text to reuse. " <>
            "link/7 draws nothing, so pass a string describing where the link goes"
  end

  defp normalize_link_contents(other) do
    raise ArgumentError, "link :contents must be a string, got: #{inspect(other)}"
  end

  defp normalize_annotation_border(:none), do: :none

  defp normalize_annotation_border({horizontal, vertical, width})
       when is_number(horizontal) and is_number(vertical) and is_number(width) and
              horizontal >= 0 and vertical >= 0 and width >= 0 do
    {horizontal, vertical, width}
  end

  defp normalize_annotation_border(other) do
    raise ArgumentError,
          "border must be :none or {horizontal, vertical, width}, got: #{inspect(other)}"
  end

  # Field flag bits from the PDF specification, table 226. Bit numbering is
  # 1-based there, so ReadOnly is bit 1 and the value is 1 <<< 0.
  @field_flag_read_only 1
  @field_flag_required 2
  @field_flag_no_export 4
  @field_flag_multiline 4096
  @field_flag_password 8192
  @field_flag_combo 131_072
  @field_flag_edit 262_144
  @field_flag_sort 524_288
  # Bit 15. Without it a viewer lets the user deselect the whole group by
  # clicking the selected button, which is rarely what a radio group means.
  @field_flag_no_toggle_to_off 16_384
  # Bit 16 turns a /Btn field into a radio group, bit 17 into a push button.
  # A field with neither is a checkbox.
  @field_flag_radio 32_768
  @field_flag_push_button 65_536

  @doc false
  @spec add_form_field(
          t(),
          form_field_type(),
          String.t(),
          {number(), number(), number(), number()},
          keyword()
        ) :: t()
  # credo:disable-for-next-line Credo.Check.Refactor.ABCSize
  def add_form_field(%__MODULE__{} = pdf, type, name, {x1, y1, x2, y2}, opts)
      when type in [:text, :checkbox, :choice, :push_button, :signature] and is_binary(name) and
             is_list(opts) do
    refuse_in_form_xobject!(pdf, field_function(type))

    if name == "" do
      raise ArgumentError, "form field name must not be empty"
    end

    page_number = Keyword.get(opts, :page, pdf.current_page)

    unless Map.has_key?(pdf.pages, page_number) do
      raise ArgumentError, "unknown page: #{page_number}"
    end

    if Enum.any?(pdf.form_fields, &(&1.name == name)) do
      raise ArgumentError,
            "duplicate form field name: #{inspect(name)}. Field names address values in the " <>
              "filled document, so they must be unique."
    end

    field = %{
      type: type,
      name: name,
      page_number: page_number,
      # PDF wants lower-left / upper-right, so normalise rather than emitting a
      # rectangle a viewer would treat as empty.
      rect: {min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2)},
      value: normalize_field_value(type, Keyword.get(opts, :value)),
      flags: field_flags(type, opts),
      font: normalize_field_font(pdf, type, name, Keyword.get(opts, :font, "Helvetica")),
      size: normalize_field_size(Keyword.get(opts, :size, 0)),
      border: normalize_annotation_border(Keyword.get(opts, :border, :none))
    }

    field =
      field
      |> maybe_put_field(:max_length, normalize_max_length(Keyword.get(opts, :max_length)))
      |> maybe_put_field(:tooltip, Keyword.get(opts, :tooltip))
      |> maybe_put_field(:options, normalize_choice_options(type, Keyword.get(opts, :options)))
      |> maybe_put_field(:action, normalize_action(type, Keyword.get(opts, :action)))
      |> maybe_put_field(:label, normalize_label(type, Keyword.get(opts, :label)))
      |> maybe_put_field(:full_font, normalize_full_font(type, Keyword.get(opts, :full_font)))
      |> maybe_put_field(:align, normalize_align(type, Keyword.get(opts, :align)))
      |> Map.put(:created_outside_structure, pdf.structure_stack == [])

    refuse_invisible_signature!(field, {x1, y1, x2, y2}, Keyword.get(opts, :invisible))
    refuse_unusable_field_font!(pdf, field)
    refuse_unencodable_field_text!(field)
    refuse_missing_field_glyphs!(pdf, field)
    refuse_value_outside_options!(field)

    {%__MODULE__{} = pdf, field} = own_widgets(pdf, field)
    %__MODULE__{pdf | form_fields: pdf.form_fields ++ [field]}
  end

  # A widget annotation is not content, so in a tagged document the structure
  # tree has to own it outright, as it owns a link: ISO 14289-1 clause 7.18.4
  # requires it to sit in a Form element, and a Form without a Role attribute
  # may have only that one child. So each widget gets a Form element of its
  # own, appended to the innermost open element, which the caller chose as the
  # field's context - the paragraph holding its label, say. A radio group gets
  # one per button, in button order. The widget takes its annotation id from
  # the links' counter, which is how the element names it through /OBJR.
  #
  # With no element open the widget is outside the structure, and gets no
  # Form element; :created_outside_structure records it for the export check.
  defp own_widgets(%__MODULE__{structure_stack: []} = pdf, field), do: {pdf, field}

  defp own_widgets(%__MODULE__{} = pdf, %{type: :radio, widgets: widgets} = field) do
    {widgets, pdf} =
      Enum.map_reduce(widgets, pdf, fn widget, pdf ->
        {pdf, id} = append_form_element(pdf, widget.page_number)
        {Map.put(widget, :annotation_id, id), pdf}
      end)

    {pdf, %{field | widgets: widgets}}
  end

  defp own_widgets(%__MODULE__{} = pdf, field) do
    {pdf, id} = append_form_element(pdf, field.page_number)
    {pdf, Map.put(field, :annotation_id, id)}
  end

  defp append_form_element(%__MODULE__{structure_stack: [element | rest]} = pdf, page_number) do
    id = pdf.next_annotation_id
    form = %{tag: :form, page_number: page_number, mcid: nil, kids: [], annotation_ids: [id]}
    element = %{element | kids: [form | element.kids]}
    {%__MODULE__{pdf | structure_stack: [element | rest], next_annotation_id: id + 1}, id}
  end

  # Quadding, written as /Q (ISO 32000-1 Table 222). Left is the default, so
  # it is not stored: a field without :align is left-aligned.
  defp normalize_align(type, align) when type in [:text, :choice] and align in [nil, :left],
    do: nil

  defp normalize_align(type, align) when type in [:text, :choice] and align in [:center, :right],
    do: align

  defp normalize_align(type, align) when type in [:text, :choice],
    do:
      raise(
        ArgumentError,
        ":align must be :left, :center or :right, got: #{inspect(align)}"
      )

  defp normalize_align(_type, nil), do: nil

  defp normalize_align(type, _align),
    do: raise(ArgumentError, "#{type} fields do not take :align")

  # An invisible signature field has a zero rectangle and no appearance, so it
  # is stored as that rectangle and nothing else marks it: all four position
  # arguments must be 0, and it can draw no :label. ISO 32000-1 12.7.4.5:
  # "Signature fields that are not intended to be visible shall have an
  # annotation rectangle that has zero height and width."
  defp refuse_invisible_signature!(%{type: :signature} = field, {x1, y1, x2, y2}, true) do
    if Map.has_key?(field, :label) do
      raise ArgumentError,
            "signature field #{inspect(field.name)} is invisible: true and has a :label. An " <>
              "invisible signature has no appearance to draw the label in. Remove the :label, " <>
              "or drop invisible: true."
    end

    unless {x1, y1, x2, y2} == {0, 0, 0, 0} do
      raise ArgumentError,
            "signature field #{inspect(field.name)} is invisible: true, but was given the " <>
              "rectangle x #{Object.num(x1)}, y #{Object.num(y1)}, width " <>
              "#{Object.num(x2 - x1)}, height #{Object.num(y2 - y1)}. An invisible " <>
              "signature's rectangle is [0 0 0 0]: pass 0, 0, 0, 0, or drop invisible: true."
    end

    :ok
  end

  defp refuse_invisible_signature!(%{type: :signature}, _rect, invisible)
       when invisible in [nil, false],
       do: :ok

  defp refuse_invisible_signature!(%{type: :signature}, _rect, other),
    do: raise(ArgumentError, "invisible must be a boolean, got: #{inspect(other)}")

  defp refuse_invisible_signature!(_field, _rect, _invisible), do: :ok

  # A choice field that is not editable can only hold one of its options: /V
  # names "the selected item, as given in the field dictionary's Opt array"
  # (ISO 32000-1 12.7.4.4), and the field's appearance draws it. Each option
  # is its own export value. Warned in 0.3.10 (W8).
  defp refuse_value_outside_options!(%{type: :choice, value: value, options: options} = field)
       when value != "" do
    editable = Bitwise.band(field.flags, @field_flag_edit) != 0

    unless editable or value in options do
      raise ArgumentError,
            "choice field #{inspect(field.name)} has the value #{inspect(value)}, which is not " <>
              "one of its options. A choice field that is not editable can only hold one of " <>
              "its options: add it to options:, or pass editable: true."
    end

    :ok
  end

  defp refuse_value_outside_options!(_field), do: :ok

  # A standard-14 field font is written in /DR with /WinAnsiEncoding, and the
  # field's appearance draws its text in that encoding, so it can only hold
  # what WinAnsi encodes. Warned since 0.3.6 (J4). The first character that
  # cannot be drawn is named, from the value, then the options, then the
  # label. The one exemption is a line break in the value of a multiline text
  # field: its appearance breaks the line there rather than drawing a glyph.
  # Anywhere else - a single-line value, an option, a label - a line break is
  # checked like any other character.
  defp refuse_unencodable_field_text!(%{type: type, font: font} = field)
       when type in [:text, :choice, :push_button, :signature] do
    texts =
      [checked_value(field) | Map.get(field, :options, [])] ++ [Map.get(field, :label)]

    with true <- Font.standard_font?(font),
         codepoint when is_integer(codepoint) <-
           texts
           |> Enum.filter(&is_binary/1)
           |> Enum.find_value(&WinAnsi.first_unencodable/1) do
      unicode = codepoint |> Integer.to_string(16) |> String.pad_leading(4, "0")

      raise ArgumentError,
            "#{Accessibility.field_kind(type)} #{inspect(field.name)} uses the standard font " <>
              "#{inspect(font)}, which cannot draw #{inspect(<<codepoint::utf8>>)} " <>
              "(U+#{unicode}): its encoding is WinAnsi. Register a TrueType or OpenType font " <>
              "that has the character and use it for the field."
    end

    :ok
  end

  defp refuse_unencodable_field_text!(_field), do: :ok

  # An embedded font with no glyph for a character draws it as glyph 0, a
  # blank: the field's value, an option, a caption or a label would show a
  # gap. Fields with embedded fonts are new in 0.4.0, so this is refused from
  # the start. The check and the message are page text's (W9, in
  # Tincture.PDF.Ops): a code point the cmap does not list, or lists with
  # glyph 0, is missing; a default-ignorable code point is not counted.
  defp refuse_missing_field_glyphs!(%__MODULE__{} = pdf, %{font: font} = field) do
    missing =
      ([checked_value(field) | Map.get(field, :options, [])] ++ [Map.get(field, :label)])
      |> Enum.filter(&is_binary/1)
      |> Enum.flat_map(&Ops.missing_glyphs(pdf, font, &1))

    if missing != [], do: raise(ArgumentError, Ops.missing_glyph_message(missing))

    :ok
  end

  defp checked_value(%{type: :text, value: value, flags: flags}) when is_binary(value) do
    if Bitwise.band(flags, @field_flag_multiline) != 0,
      do: String.replace(value, ["\r\n", "\n", "\r"], ""),
      else: value
  end

  defp checked_value(field), do: Map.get(field, :value)

  @doc """
  Add a radio button group: one field, one widget per choice.

  Unlike every other field type this is not one dictionary. The specification
  models a radio group as a parent field holding the value, with a kid widget
  for each button, and the button's export value is the name of its "on"
  appearance state. Choosing a button sets the parent's value to that name.

  `buttons` is a list of keyword lists, each needing `:value`, `:x`, `:y` and
  `:size`, and optionally `:page`.
  """
  @spec add_radio_group(t(), String.t(), [keyword()], keyword()) :: t()
  # credo:disable-for-next-line Credo.Check.Refactor.ABCSize
  def add_radio_group(%__MODULE__{} = pdf, name, buttons, opts)
      when is_binary(name) and is_list(buttons) and is_list(opts) do
    refuse_in_form_xobject!(pdf, "Tincture.radio_group/4")

    if name == "" do
      raise ArgumentError, "form field name must not be empty"
    end

    if buttons == [] do
      raise ArgumentError, "a radio group needs at least one button"
    end

    if Enum.any?(pdf.form_fields, &(&1.name == name)) do
      raise ArgumentError,
            "duplicate form field name: #{inspect(name)}. Field names address values in the " <>
              "filled document, so they must be unique."
    end

    [first_widget | _] = widgets = Enum.map(buttons, &normalize_radio_widget(pdf, &1, opts))
    export_values = Enum.map(widgets, & &1.export_value)

    duplicates = export_values -- Enum.uniq(export_values)

    if duplicates != [] do
      raise ArgumentError,
            "duplicate radio button value(s): #{inspect(Enum.uniq(duplicates))}. " <>
              "A button's value identifies which one is selected, so they must be distinct."
    end

    selected = normalize_radio_selection(Keyword.get(opts, :selected), export_values)

    flags =
      opts
      |> field_flags(:radio)
      |> flag_if(Keyword.get(opts, :allow_deselect, false) == false, @field_flag_no_toggle_to_off)

    field =
      %{
        type: :radio,
        name: name,
        # A radio group's own rectangle is meaningless - the kids carry the
        # geometry - but the field shape requires one, so use the first kid's.
        page_number: first_widget.page_number,
        rect: first_widget.rect,
        value: selected,
        flags: flags,
        font: normalize_field_font(pdf, :radio, name, Keyword.get(opts, :font, "Helvetica")),
        size: normalize_field_size(Keyword.get(opts, :size, 0)),
        border: normalize_annotation_border(Keyword.get(opts, :border, :none)),
        widgets: widgets
      }
      |> maybe_put_field(:tooltip, Keyword.get(opts, :tooltip))
      |> Map.put(:created_outside_structure, pdf.structure_stack == [])

    {%__MODULE__{} = pdf, field} = own_widgets(pdf, field)
    %__MODULE__{pdf | form_fields: pdf.form_fields ++ [field]}
  end

  defp normalize_radio_widget(pdf, button, opts) when is_list(button) do
    value = Keyword.get(button, :value)

    unless is_binary(value) and value != "" do
      raise ArgumentError,
            "each radio button needs a non-empty string :value, got: #{inspect(value)}"
    end

    if value == "Off" do
      raise ArgumentError,
            ~s(a radio button cannot use "Off" as its value: the specification reserves it ) <>
              "for the state where nothing is selected"
    end

    x = fetch_number!(button, :x)
    y = fetch_number!(button, :y)
    size = fetch_number!(button, :size)

    unless size > 0 do
      raise ArgumentError, "radio button :size must be positive, got: #{inspect(size)}"
    end

    page_number = Keyword.get(button, :page, Keyword.get(opts, :page, pdf.current_page))

    unless Map.has_key?(pdf.pages, page_number) do
      raise ArgumentError, "unknown page: #{page_number}"
    end

    %{export_value: value, page_number: page_number, rect: {x, y, x + size, y + size}}
  end

  defp normalize_radio_widget(_pdf, other, _opts),
    do:
      raise(
        ArgumentError,
        "each radio button must be a keyword list with :value, :x, :y and :size, " <>
          "got: #{inspect(other)}"
      )

  defp fetch_number!(button, key) do
    case Keyword.get(button, key) do
      value when is_number(value) ->
        value

      other ->
        raise ArgumentError,
              "radio button #{inspect(key)} must be a number, got: #{inspect(other)}"
    end
  end

  defp normalize_radio_selection(nil, _export_values), do: ""

  defp normalize_radio_selection(selected, export_values) when is_binary(selected) do
    if selected in export_values do
      selected
    else
      raise ArgumentError,
            "selected radio value #{inspect(selected)} is not one of #{inspect(export_values)}"
    end
  end

  defp normalize_radio_selection(other, _export_values),
    do: raise(ArgumentError, ":selected must be a string, got: #{inspect(other)}")

  defp maybe_put_field(field, _key, nil), do: field
  defp maybe_put_field(field, key, value), do: Map.put(field, key, value)

  defp normalize_field_value(:checkbox, nil), do: false
  defp normalize_field_value(:checkbox, value) when is_boolean(value), do: value

  defp normalize_field_value(:checkbox, other),
    do: raise(ArgumentError, "checkbox value must be a boolean, got: #{inspect(other)}")

  # Neither of these holds a value: a push button acts, and a signature field is
  # filled by whoever signs it.
  defp normalize_field_value(type, nil) when type in [:push_button, :signature], do: ""

  defp normalize_field_value(type, _value) when type in [:push_button, :signature],
    do: raise(ArgumentError, "#{type} fields do not take a :value")

  defp normalize_field_value(_type, nil), do: ""
  defp normalize_field_value(_type, value) when is_binary(value), do: value

  defp normalize_field_value(type, other),
    do: raise(ArgumentError, "#{type} field value must be a string, got: #{inspect(other)}")

  # A size of 0 means "auto": the viewer picks a size that fits the box. That
  # is the sane default for a field whose height the caller chose.
  #
  # Whole sizes stay integers so the /DA string reads "0 Tf" rather than
  # "0.0 Tf" - both are legal, but the integer form is what every other
  # generator emits and what a human reading the PDF expects.
  # A field's value is rendered by the viewer from its /DA string, which
  # resolves against the AcroForm resource dictionary. A field that draws
  # text - a text or choice field's value, a push button's caption, a
  # signature's label - may name a registered font: /DR then references its
  # embedded Type0 dictionary. A checkbox or radio button draws no text, and
  # keeps the standard 14.
  defp normalize_field_font(%__MODULE__{} = pdf, type, name, font_name)
       when is_binary(font_name) do
    cond do
      Font.standard_font?(font_name) ->
        font_name

      not Map.has_key?(pdf.embedded_fonts, font_name) ->
        raise ArgumentError,
              "form field font #{inspect(font_name)} is neither one of the standard 14 fonts " <>
                "nor a font registered with register_ttf_font/4 or register_otf_font/4."

      type in [:text, :choice, :push_button, :signature] ->
        font_name

      true ->
        kind = Accessibility.field_kind(type)

        raise ArgumentError,
              "#{kind} #{inspect(name)} uses the embedded font #{inspect(font_name)}, but a " <>
                "#{kind} draws no text, so it has no use for one; checkboxes and radio " <>
                "buttons use one of the standard 14 fonts."
    end
  end

  defp normalize_field_font(_pdf, _type, _name, other),
    do: raise(ArgumentError, "form field font must be a string, got: #{inspect(other)}")

  # Stored only when true, and only where it means something.
  defp normalize_full_font(type, true) when type in [:text, :choice], do: true
  defp normalize_full_font(_type, value) when value in [nil, false, true], do: nil

  defp normalize_full_font(_type, other),
    do: raise(ArgumentError, "full_font must be a boolean, got: #{inspect(other)}")

  # A field a viewer lets someone type into draws characters the document did
  # not contain, with the embedded font named by /DA. So that font must be
  # embedded whole, and its licence must allow editable embedding.
  defp refuse_unusable_field_font!(%__MODULE__{} = pdf, %{font: font} = field) do
    case Map.fetch(pdf.embedded_fonts, font) do
      {:ok, embedded_font} ->
        if editable_field?(field) do
          refuse_subset_field_font!(field, embedded_font)
          refuse_field_font_permission!(field, embedded_font)
        end

        :ok

      :error ->
        :ok
    end
  end

  @doc false
  @spec editable_field?(form_field()) :: boolean()
  def editable_field?(%{type: :text, flags: flags}),
    do: Bitwise.band(flags, @field_flag_read_only) == 0

  def editable_field?(%{type: :choice, flags: flags}),
    do:
      Bitwise.band(flags, @field_flag_edit) != 0 and
        Bitwise.band(flags, @field_flag_read_only) == 0

  def editable_field?(_field), do: false

  defp refuse_subset_field_font!(field, embedded_font) do
    unless Map.get(field, :full_font) == true or Map.get(embedded_font, :subset) == :none do
      raise ArgumentError,
            "#{Accessibility.field_kind(field.type)} #{inspect(field.name)} uses the embedded " <>
              "font #{inspect(field.font)}, which is subset to the glyphs this document draws. " <>
              "A viewer cannot render characters someone types into the field if they are " <>
              "missing from the subset. Pass full_font: true, or register the font with " <>
              "subset: :none, to embed the whole font; or make the field " <>
              read_only_advice(field.type) <> "."
    end
  end

  # Not configurable: enforce_embedding_permissions governs drawn text, where
  # the document is read-only. A field invites the edits the licence covers.
  defp refuse_field_font_permission!(field, embedded_font) do
    metrics = Map.get(embedded_font, :ttf_metrics, %{})

    case Map.get(metrics, :os2_fs_type) do
      fs_type when is_integer(fs_type) ->
        version = Map.get(metrics, :os2_version)
        permission = EmbeddingPermission.permission(fs_type, version)

        case field_font_refusal(fs_type, version, permission) do
          nil ->
            :ok

          reason ->
            raise ArgumentError,
                  "#{Accessibility.field_kind(field.type)} #{inspect(field.name)} uses the " <>
                    "embedded font #{inspect(field.font)}, whose OS/2 fsType (#{fs_type}) " <>
                    reason <>
                    ". Filling a form field formats new text with the font, which needs " <>
                    "Editable or Installable embedding. Use a font licensed for editable " <>
                    "embedding, or make the field " <> read_only_advice(field.type) <> "."
        end

      _no_os2_table ->
        :ok
    end
  end

  defp field_font_refusal(fs_type, version, permission) do
    cond do
      Bitwise.band(fs_type, 0x0200) != 0 ->
        "allows bitmap embedding only, with no outlines to draw typed text"

      permission == :editable or permission == :installable ->
        nil

      malformed_permission?(fs_type, version) ->
        "sets more than one embedding permission, which OS/2 version 3 and later forbid; " <>
          "it is read as #{permission_label(permission)}"

      true ->
        permission_refusal(permission)
    end
  end

  # From OS/2 version 3 the permission bits are mutually exclusive.
  defp malformed_permission?(fs_type, version) do
    several? = Enum.count([0x0002, 0x0004, 0x0008], &(Bitwise.band(fs_type, &1) != 0)) > 1
    several? and not (is_integer(version) and version <= 2)
  end

  defp permission_refusal(:restricted),
    do: "is Restricted License: the font must not be embedded without the owner's permission"

  defp permission_refusal(:preview_and_print), do: "allows Preview & Print embedding only"

  defp permission_label(:restricted), do: "Restricted License"
  defp permission_label(:preview_and_print), do: "Preview & Print"

  defp read_only_advice(:choice), do: "read_only: true or not editable"
  defp read_only_advice(_type), do: "read_only: true"

  defp normalize_field_size(value) when is_integer(value) and value >= 0, do: value

  defp normalize_field_size(value) when is_float(value) and value >= 0 do
    if value == Float.round(value), do: trunc(value), else: value
  end

  defp normalize_field_size(other),
    do: raise(ArgumentError, "font size must be >= 0 (0 means auto), got: #{inspect(other)}")

  defp normalize_max_length(nil), do: nil
  defp normalize_max_length(value) when is_integer(value) and value > 0, do: value

  defp normalize_max_length(other),
    do: raise(ArgumentError, "max_length must be a positive integer, got: #{inspect(other)}")

  defp normalize_choice_options(:choice, options) when is_list(options) and options != [] do
    Enum.map(options, fn
      option when is_binary(option) ->
        option

      other ->
        raise ArgumentError, "choice options must be strings, got: #{inspect(other)}"
    end)
  end

  defp normalize_choice_options(:choice, other),
    do:
      raise(
        ArgumentError,
        "a choice field needs a non-empty :options list, got: #{inspect(other)}"
      )

  defp normalize_choice_options(_type, nil), do: nil

  defp normalize_choice_options(type, _options),
    do: raise(ArgumentError, "#{type} fields do not take :options")

  defp normalize_action(:push_button, nil),
    do:
      raise(
        ArgumentError,
        "a push button needs an :action - it holds no value, so without one it does nothing. " <>
          "Use :reset, {:url, url} or {:submit, url}."
      )

  defp normalize_action(:push_button, :reset), do: :reset

  defp normalize_action(:push_button, {kind, url})
       when kind in [:url, :submit] and is_binary(url) and url != "",
       do: {kind, url}

  defp normalize_action(:push_button, other),
    do:
      raise(
        ArgumentError,
        "unsupported button action: #{inspect(other)}. " <>
          "Expected :reset, {:url, url} or {:submit, url}."
      )

  defp normalize_action(_type, nil), do: nil

  defp normalize_action(type, _action),
    do: raise(ArgumentError, "#{type} fields do not take an :action")

  defp normalize_label(:push_button, nil), do: nil
  defp normalize_label(:push_button, label) when is_binary(label), do: label

  defp normalize_label(:push_button, other),
    do: raise(ArgumentError, "button :label must be a string, got: #{inspect(other)}")

  defp normalize_label(:signature, nil), do: nil
  defp normalize_label(:signature, label) when is_binary(label), do: label

  defp normalize_label(:signature, other),
    do: raise(ArgumentError, "signature :label must be a string, got: #{inspect(other)}")

  defp normalize_label(_type, nil), do: nil

  defp normalize_label(type, _label),
    do: raise(ArgumentError, "#{type} fields do not take a :label")

  defp field_flags(opts, type) when is_list(opts), do: field_flags(type, opts)

  defp field_flags(type, opts) do
    base =
      0
      |> flag_if(Keyword.get(opts, :read_only, false), @field_flag_read_only)
      |> flag_if(Keyword.get(opts, :required, false), @field_flag_required)
      |> flag_if(Keyword.get(opts, :no_export, false), @field_flag_no_export)

    type_flags(type, base, opts)
  end

  defp type_flags(:text, base, opts) do
    base
    |> flag_if(Keyword.get(opts, :multiline, false), @field_flag_multiline)
    |> flag_if(Keyword.get(opts, :password, false), @field_flag_password)
  end

  defp type_flags(:choice, base, opts) do
    base
    |> flag_if(Keyword.get(opts, :dropdown, true), @field_flag_combo)
    |> flag_if(Keyword.get(opts, :editable, false), @field_flag_edit)
    |> flag_if(Keyword.get(opts, :sort, false), @field_flag_sort)
  end

  defp type_flags(:checkbox, base, _opts), do: base
  defp type_flags(:radio, base, _opts), do: Bitwise.bor(base, @field_flag_radio)
  defp type_flags(:push_button, base, _opts), do: Bitwise.bor(base, @field_flag_push_button)
  defp type_flags(:signature, base, _opts), do: base

  defp flag_if(flags, true, bit), do: Bitwise.bor(flags, bit)
  defp flag_if(flags, false, _bit), do: flags

  defp flag_if(_flags, other, _bit),
    do: raise(ArgumentError, "form field flags must be booleans, got: #{inspect(other)}")

  @doc false
  @spec set_metadata(t(), map() | keyword()) :: t()
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def set_metadata(%__MODULE__{} = pdf, metadata) when is_map(metadata) or is_list(metadata) do
    refuse_in_form_xobject!(pdf, "Tincture.set_metadata/2")

    normalized =
      metadata
      |> Enum.into(%{})
      |> Enum.reduce(%{}, fn {key, value}, acc ->
        normalized_key =
          case key do
            :title -> :title
            :author -> :author
            :keywords -> :keywords
            :subject -> :subject
            :creator -> :creator
            "title" -> :title
            "author" -> :author
            "keywords" -> :keywords
            "subject" -> :subject
            "creator" -> :creator
            _ -> :ignore
          end

        case normalized_key do
          :ignore ->
            acc

          key_atom ->
            # credo:disable-for-next-line Credo.Check.Refactor.Nesting
            if is_binary(value) do
              Map.put(acc, key_atom, value)
            else
              raise ArgumentError, "metadata values must be strings"
            end
        end
      end)

    %__MODULE__{pdf | metadata: normalized}
  end
end
