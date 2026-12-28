defmodule Tincture.Font do
  @moduledoc false

  alias Tincture.Font.AFM
  alias Tincture.Font.Metrics
  alias Tincture.Font.Standard
  alias Tincture.PDF.WinAnsi
  alias Tincture.Unicode

  @spec registered_fonts() :: [String.t()]
  def registered_fonts do
    Metrics.registered_fonts()
  end

  @spec afm(String.t()) :: {:ok, AFM.t()} | :error
  def afm(font_name) when is_binary(font_name) do
    Metrics.fetch_afm(font_name)
  end

  @spec standard_font?(String.t()) :: boolean()
  def standard_font?(font_name) when is_binary(font_name) do
    Standard.standard_font?(font_name)
  end

  @spec font_available?(String.t()) :: boolean()
  def font_available?(font_name) when is_binary(font_name) do
    standard_font?(font_name) or match?({:ok, _}, afm(font_name))
  end

  @spec latin_standard_font?(String.t()) :: boolean()
  def latin_standard_font?(font_name) when is_binary(font_name), do: Standard.latin?(font_name)

  # Whether a font that is not embedded can draw a character on a page. ASCII
  # is written as it is, in the font's own encoding; the Latin standard fonts
  # also have the rest of WinAnsi. Symbol, ZapfDingbats and a font known only
  # by its AFM file have encodings of their own, which Tincture does not map.
  @spec draws?(String.t(), non_neg_integer()) :: boolean()
  def draws?(_font_name, codepoint) when codepoint < 128, do: true

  def draws?(font_name, codepoint),
    do: Standard.latin?(font_name) and WinAnsi.code(codepoint) != nil

  @spec ascii?(binary()) :: boolean()
  def ascii?(<<byte, rest::binary>>) when byte < 128, do: ascii?(rest)
  def ascii?(rest), do: rest == ""

  # Resolves the standard 14 fonts and AFM files only. An embedded TrueType
  # font has no AFM - its metrics are parsed at registration and live on the
  # document - so this raises for one. To measure any font a document knows,
  # go through `Tincture.Font.Context`, which falls back to here.
  @spec text_width(String.t(), number(), String.t()) :: float()
  def text_width(font_name, size, text)
      when is_binary(font_name) and is_number(size) and size > 0 and is_binary(text) do
    total_units =
      if standard_font?(font_name) do
        text_width_standard(font_name, text)
      else
        text_width_afm(font_name, text)
      end

    total_units * size / 1000
  end

  defp text_width_afm(font_name, text) do
    afm_metrics =
      case afm(font_name) do
        {:ok, parsed_afm} -> parsed_afm
        :error -> raise ArgumentError, "unknown font: #{font_name}"
      end

    {total_units, _prev_glyph} =
      text
      |> String.to_charlist()
      |> Enum.reduce({0, nil}, fn codepoint, {acc, prev_glyph} ->
        if skip_unmapped_zero_advance_codepoint?(codepoint) do
          {acc, prev_glyph}
        else
          # credo:disable-for-next-line Credo.Check.Refactor.Nesting
          code = if codepoint >= 0 and codepoint <= 255, do: codepoint, else: -1
          width = AFM.width_for_code(afm_metrics, code)
          glyph = AFM.glyph_name_for_code(afm_metrics, code)
          kern = AFM.kerning_adjust(afm_metrics, prev_glyph, glyph)
          {acc + width + kern, glyph}
        end
      end)

    total_units
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp text_width_standard(font_name, text) do
    metrics =
      case Standard.fetch_metrics(font_name) do
        {:ok, parsed_metrics} -> parsed_metrics
        :error -> raise ArgumentError, "unknown font: #{font_name}"
      end

    latin? = Standard.latin?(font_name)

    {total_units, _prev_code} =
      text
      |> String.to_charlist()
      |> Enum.reduce({0, nil}, fn codepoint, {acc, prev_code} ->
        if skip_unmapped_zero_advance_codepoint?(codepoint) do
          {acc, prev_code}
        else
          code = standard_code(latin?, codepoint)
          width = Map.get(metrics.widths_by_code, code, 0)

          # credo:disable-for-lines:2 Credo.Check.Refactor.Nesting
          kern =
            case prev_code do
              nil -> 0
              left -> Map.get(metrics.kern_by_code, {left, code}, 0)
            end

          {acc + width + kern, code}
        end
      end)

    total_units
  end

  defp standard_code(_latin?, codepoint) when codepoint < 128, do: codepoint
  defp standard_code(true, codepoint), do: WinAnsi.code(codepoint) || -1
  defp standard_code(false, codepoint) when codepoint <= 255, do: codepoint
  defp standard_code(false, _codepoint), do: -1

  # A default-ignorable code point, such as a soft hyphen, is left out of the
  # text drawn (Tincture.Font.Context.drawn_text/3), so it has no width.
  defp skip_unmapped_zero_advance_codepoint?(codepoint)
       when is_integer(codepoint) and codepoint > 127 do
    Unicode.default_ignorable?(codepoint) or
      (codepoint > 255 and Unicode.zero_advance_codepoint?(codepoint))
  end

  defp skip_unmapped_zero_advance_codepoint?(_codepoint), do: false
end
