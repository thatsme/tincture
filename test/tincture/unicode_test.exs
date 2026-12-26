defmodule Tincture.UnicodeTest do
  use ExUnit.Case

  alias Tincture.Unicode

  test "default_ignorable?/1 answers for every code point as a search of the ranges does" do
    ranges = Unicode.default_ignorable_ranges()
    # How it was answered through 0.5.8.
    searched = fn codepoint -> Enum.any?(ranges, &(codepoint in &1)) end

    assert Enum.reject(0..0x10FFFF, &(Unicode.default_ignorable?(&1) == searched.(&1))) == []

    # The total that Unicode's own file gives.
    assert Enum.count(0..0x10FFFF, &Unicode.default_ignorable?/1) == 4174
    refute Unicode.default_ignorable?(-1)
    refute Unicode.default_ignorable?(0x110000)
  end

  # The regular expression follows the Unicode tables of the OTP it runs on, so
  # this is to be run on each version that CI has.
  test "combining_mark_codepoint?/1 answers for every code point as through 0.5.8" do
    different =
      0..0x10FFFF
      |> Stream.chunk_every(0x10000)
      |> Task.async_stream(
        fn codepoints ->
          Enum.reject(codepoints, &(Unicode.combining_mark_codepoint?(&1) == mark_in_058?(&1)))
        end,
        timeout: 60_000
      )
      |> Enum.flat_map(fn {:ok, codepoints} -> codepoints end)

    assert different == []
    refute Unicode.combining_mark_codepoint?(-1)
    refute Unicode.combining_mark_codepoint?(nil)
  end

  @blocks [0x0300..0x036F, 0x1AB0..0x1AFF, 0x1DC0..0x1DFF, 0x20D0..0x20FF, 0xFE20..0xFE2F]

  defp mark_in_058?(codepoint) do
    Enum.any?(@blocks, &(codepoint in &1)) or
      Regex.match?(~r/^\p{M}$/u, <<codepoint::utf8>>)
  rescue
    # A surrogate has no UTF-8 form.
    ArgumentError -> false
  end

  test "zero_advance_codepoint?/1 returns true for variation selectors" do
    assert Unicode.zero_advance_codepoint?(0xFE0F)
    assert Unicode.zero_advance_codepoint?(0xE0100)
  end

  test "zero_advance_codepoint?/1 returns true for join controls" do
    assert Unicode.zero_advance_codepoint?(0x200C)
    assert Unicode.zero_advance_codepoint?(0x200D)
    assert Unicode.zero_advance_codepoint?(0x2060)
  end

  test "zero_advance_codepoint?/1 returns true for combining marks" do
    assert Unicode.zero_advance_codepoint?(0x0301)
    assert Unicode.zero_advance_codepoint?(0x1AB2)
    assert Unicode.zero_advance_codepoint?(0x1DC1)
    assert Unicode.zero_advance_codepoint?(0x20D0)
    assert Unicode.zero_advance_codepoint?(0xFE20)
  end

  test "zero_advance_codepoint?/1 returns true for script-specific combining marks" do
    assert Unicode.zero_advance_codepoint?(0x05B0)
    assert Unicode.zero_advance_codepoint?(0x064E)
    assert Unicode.zero_advance_codepoint?(0x093C)
  end

  test "zero_advance_codepoint?/1 returns false for normal spacing codepoints" do
    refute Unicode.zero_advance_codepoint?(?A)
    refute Unicode.zero_advance_codepoint?(0x2603)
    refute Unicode.zero_advance_codepoint?(0x1F600)
  end
end
