defmodule Tincture.Typography.LineBreakTest do
  use ExUnit.Case

  alias Tincture.Typography.LineBreak

  test "break_text/4 keeps words on one line when width fits exactly" do
    # Courier at 10pt => each character is 6pt in standard metrics.
    assert LineBreak.break_text("one two", "Courier", 10, 42) == ["one two"]
  end

  test "break_text/4 performs greedy ragged-left wrapping by width" do
    assert LineBreak.break_text("alpha beta gamma", "Courier", 10, 42) == [
             "alpha",
             "beta",
             "gamma"
           ]
  end

  test "break_text/4 uses hyphenation for long words" do
    assert LineBreak.break_text("hyphenation", "Courier", 10, 42) == ["hyphen-", "ation"]

    assert LineBreak.break_text("hyphenation", "Courier", 10, 24) == [
             "hy-",
             "phen-",
             "a-",
             "tion"
           ]
  end

  test "break_text/5 supports hyphen left/right minima controls" do
    assert LineBreak.break_text("hyphenation", "Courier", 10, 42,
             hyphen_left_min: 4,
             hyphen_right_min: 4
           ) == ["hyphen-", "ation"]
  end

  test "break_text/5 supports mixed-locale hyphenation via locale_resolver" do
    resolver = fn
      "anker" -> :da_dk
      _word -> :en_gb
    end

    assert LineBreak.break_text("anker hyphenation", "Courier", 10, 24, locale_resolver: resolver) ==
             ["an-", "ker", "hy-", "phen-", "a-", "tion"]
  end

  # Courier at 10 points: each character is 6 points wide.
  test "break_text/5 writes a hyphen only where a line ends" do
    for characters <- 8..13 do
      lines = LineBreak.break_text("a considerable part", "Courier", 10, characters * 6)
      {ends, [last]} = Enum.split(lines, -1)

      assert Enum.all?(lines, &(String.length(&1) <= characters))
      refute Enum.any?(lines, &String.contains?(String.trim_trailing(&1, "-"), "-"))
      refute String.contains?(last, "-")

      assert Enum.map_join(ends, &(&1 <> " ")) <> last ==
               "a considerable part" |> put_breaks(lines)
    end
  end

  test "break_text/5 can end a line after a hyphen in the word, and adds none" do
    assert LineBreak.break_text("well-known", "Courier", 10, 36) == ["well-", "known"]
    assert LineBreak.break_text("well-known", "Courier", 10, 60) == ["well-known"]
  end

  test "break_text/5 fits the hyphen in the line" do
    # "consider" is eight characters, and nine with its hyphen.
    assert LineBreak.break_text("considerable", "Courier", 10, 8 * 6) == ["consid-", "erable"]
    assert LineBreak.break_text("considerable", "Courier", 10, 9 * 6) == ["consider-", "able"]
  end

  # The text with a hyphen and a space where the lines break it.
  defp put_breaks(text, lines) do
    {done, _rest} =
      Enum.map_reduce(lines, text, fn line, rest ->
        plain = String.trim_trailing(line, "-")
        {line, rest |> String.replace_prefix(plain, "") |> String.trim_leading()}
      end)

    assert text |> String.replace(" ", "") ==
             done |> Enum.join() |> String.replace(["-", " "], "")

    Enum.join(done, " ")
  end

  test "break_text/5 rejects invalid locale_resolver option" do
    assert_raise ArgumentError, "locale_resolver must be a function with arity 1", fn ->
      LineBreak.break_text("anker", "Courier", 10, 24, locale_resolver: :da_dk)
    end
  end
end
