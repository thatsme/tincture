defmodule Tincture.Typography.HyphenTest do
  use ExUnit.Case

  alias Tincture.Typography.Hyphen

  test "hyphenate/1 splits English words" do
    assert Hyphen.hyphenate("hyphenation") == ["hy", "phen", "a", "tion"]
    assert Hyphen.hyphenate("algorithm") == ["al", "gorithm"]

    assert Hyphen.hyphenate("supercalifragilisticexpialidocious") == [
             "su",
             "per",
             "cal",
             "i",
             "fra",
             "gil",
             "istic",
             "ex",
             "pi",
             "al",
             "ido",
             "cious"
           ]
  end

  test "hyphenate/1 respects known exception entries" do
    assert Hyphen.hyphenate("however") == ["how", "ever"]
  end

  test "hyphenate/1 keeps short words unchanged" do
    assert Hyphen.hyphenate("tree") == ["tree"]
  end

  test "hyphenate/2 supports additional locales loaded from .dic files" do
    assert Hyphen.hyphenate("anker", :da_dk) == ["an", "ker"]

    assert is_list(Hyphen.hyphenate("ananas", :fi_fi))
    assert is_list(Hyphen.hyphenate("ananas", :nb_no))
    assert is_list(Hyphen.hyphenate("ananas", :sv_se))
  end

  test "hyphenate/2 preserves regression corpus samples across .dic locales" do
    assert Hyphen.hyphenate("diagno", :da_dk) == ["di", "ag", "no"]
    assert Hyphen.hyphenate("asiakas", :fi_fi) == ["asia", "kas"]
    assert Hyphen.hyphenate("albuen", :nb_no) == ["al", "bu", "en"]
    assert Hyphen.hyphenate("cyklop", :sv_se) == ["cy", "klop"]
  end

  test "hyphenate/2 preserves known exception corpus parity for :en_gb and :nb_no" do
    assert Hyphen.hyphenate("however", :en_gb) == ["how", "ever"]
    assert Hyphen.hyphenate("manuscript", :en_gb) == ["ma", "nu", "script"]
    assert Hyphen.hyphenate("manuscripts", :en_gb) == ["ma", "nu", "scripts"]
    assert Hyphen.hyphenate("reciprocity", :en_gb) == ["re", "ci", "pro", "city"]
    assert Hyphen.hyphenate("something", :en_gb) == ["some", "thing"]
    assert Hyphen.hyphenate("throughout", :en_gb) == ["through", "out"]
    assert Hyphen.hyphenate("universities", :en_gb) == ["uni", "ver", "sit", "ies"]
    assert Hyphen.hyphenate("university", :en_gb) == ["uni", "ver", "sity"]

    assert Hyphen.hyphenate("andror", :nb_no) == ["and", "ror"]
    assert Hyphen.hyphenate("androren", :nb_no) == ["and", "ro", "ren"]
    assert Hyphen.hyphenate("attende", :nb_no) == ["atten", "de"]
    assert Hyphen.hyphenate("bakover", :nb_no) == ["bak", "over"]
    assert Hyphen.hyphenate("bortafor", :nb_no) == ["borta", "for"]
  end

  test "hyphenate/3 supports left_min and right_min controls" do
    assert Hyphen.hyphenate("hyphenation", :en_gb, left_min: 4) == ["hyphen", "a", "tion"]
    assert Hyphen.hyphenate("hyphenation", :en_gb, right_min: 5) == ["hy", "phen", "ation"]

    assert Hyphen.hyphenate("hyphenation", :en_gb, left_min: 4, right_min: 5) == [
             "hyphen",
             "ation"
           ]
  end

  test "hyphenate/3 rejects invalid left_min/right_min values" do
    assert_raise ArgumentError, "left_min must be a positive integer", fn ->
      Hyphen.hyphenate("hyphenation", :en_gb, left_min: 0)
    end

    assert_raise ArgumentError, "right_min must be a positive integer", fn ->
      Hyphen.hyphenate("hyphenation", :en_gb, right_min: -1)
    end
  end

  # Each was wrong through 0.5.3. scripts/hyphen_check.py compares 41,000 words
  # with pyphen; these are here so that the test suite covers each cause.
  describe "through 0.5.3 wrong:" do
    test "every pattern that matches counts, not only the longest" do
      assert Hyphen.hyphenate("different") == ["dif", "fer", "ent"]
      assert Hyphen.hyphenate("undervisning", :nb_no) == ["un", "der", "vis", "ning"]
    end

    test "patterns with accented letters, and breaks after them" do
      assert Hyphen.hyphenate("årsregnskab", :da_dk) == ["års", "regn", "skab"]
      assert Hyphen.hyphenate("økonomisk", :nb_no) == ["øko", "no", "misk"]
      assert Hyphen.hyphenate("förståelse", :sv_se) == ["för", "stå", "el", "se"]
      assert Hyphen.hyphenate("äidinkieli", :fi_fi) == ["äi", "din", "kie", "li"]
    end

    test "a letter that the patterns do not have" do
      assert Hyphen.hyphenate("considérable") == ["con", "sidér", "able"]
    end

    test "an accent that is a character of its own stays with its letter" do
      assert Hyphen.hyphenate("fo\u0308rsta\u030Aelse", :sv_se) ==
               ["fo\u0308r", "sta\u030A", "el", "se"]
    end

    test "a hyphen in the word is kept" do
      assert Hyphen.hyphenate("well-known") == ["well-known"]
      assert Hyphen.hyphenate("well-considerable") == ["well-con", "sid", "er", "able"]
    end

    test "punctuation is not part of the word" do
      assert Hyphen.hyphenate("(considerable),") == ["(con", "sid", "er", "able),"]
    end

    test "an exception keeps the capitals of the word" do
      assert Hyphen.hyphenate("However") == ["How", "ever"]
      assert Hyphen.hyphenate("UNIVERSITY") == ["UNI", "VER", "SITY"]
    end

    test "an exception that the file writes with a capital" do
      assert Hyphen.hyphenate("Moskva", :nb_no) == ["Mosk", "va"]
    end

    test "several patterns on one line of the file" do
      # "2n1otto 2n1oton", for compound words.
      assert Hyphen.hyphenate("hyvinnotto", :fi_fi) == ["hy", "vinn", "ot", "to"]
    end
  end

  test "the parts are the word, whatever the text" do
    pieces = ["å", "a\u030A", "é", "-", "--", " ", "\n", "'", "1", ".", "ß", "İ", "ﬁ", "日本", "👩‍👩‍👧"]
    pieces = pieces ++ ["considerable", "ÅRSREGNSKAB", "förståelse", "x"]

    for i <- 1..500, locale <- [:en_gb, :da_dk, :fi_fi, :nb_no, :sv_se] do
      word =
        Enum.map_join(1..(1 + :erlang.phash2({i, :length}, 6)), fn n ->
          Enum.at(pieces, :erlang.phash2({i, n}, length(pieces)))
        end)

      parts = Hyphen.hyphenate(word, locale, left_min: 1, right_min: 1)
      assert Enum.join(parts) == word
      assert "" not in parts
    end
  end

  test "text that is not UTF-8 is left whole" do
    assert Hyphen.hyphenate(<<"consid", 0xE9, "rable">>) == [<<"consid", 0xE9, "rable">>]
  end
end
