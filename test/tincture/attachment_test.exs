defmodule Tincture.AttachmentTest do
  @moduledoc """
  Tests for `Tincture.attach_file/4`.

  An embedded file stream alone is bytes no reader can reach, so these follow
  the connections: catalog to file specification, by /Names and by /AF, and
  file specification to stream, by /F and by /UF.
  """
  use ExUnit.Case, async: true

  alias Tincture.PDF.Archival
  alias Tincture.Test.MeasurableFont
  alias Tincture.Test.PDFObjects

  @csv "item,price\nbolt,0.10\n"

  defp document, do: Tincture.new() |> Tincture.text_at(50, 700, "Prices")

  defp attach(pdf, name \\ "prices.csv", data \\ @csv, opts \\ []) do
    opts = Keyword.merge([mime_type: "text/csv", relationship: :supplement], opts)
    Tincture.attach_file(pdf, name, data, opts)
  end

  defp read(pdf, opts \\ []) do
    bytes = Tincture.export(pdf, opts)
    %{objects: objects, trailer: trailer} = PDFObjects.read(bytes)
    %{bytes: bytes, objects: objects, catalog: PDFObjects.resolve(trailer["Root"], objects)}
  end

  # The catalog's name tree, as [{key, file specification reference}].
  defp name_tree(%{catalog: catalog}) do
    catalog["Names"]["EmbeddedFiles"]["Names"]
    |> Enum.chunk_every(2)
    |> Enum.map(&List.to_tuple/1)
  end

  defp specification(file, ref), do: PDFObjects.resolve(ref, file.objects)

  defp contents(file, {:ref, number}),
    do: PDFObjects.stream!(file.bytes, file.objects, number, [])

  describe "the connections" do
    test "the catalog's name tree and its /AF name the same file specification" do
      file = document() |> attach() |> read()

      assert [{_key, ref}] = name_tree(file)
      assert file.catalog["AF"] == [ref]
      assert %{"Type" => {:name, "Filespec"}} = specification(file, ref)
    end

    test "/F and /UF both lead to the bytes attached" do
      file = document() |> attach() |> read()
      [{_key, ref}] = name_tree(file)
      %{"EF" => %{"F" => f, "UF" => uf}} = specification(file, ref)

      assert contents(file, f) == @csv
      assert contents(file, uf) == @csv
    end

    test "every one of several attachments is reached by both, with its own bytes" do
      expected = for n <- 1..12, into: %{}, do: {"file-#{n}.txt", "contents #{n}"}

      file =
        expected
        |> Enum.reduce(document(), fn {name, data}, pdf -> attach(pdf, name, data) end)
        |> read()

      refs = file |> name_tree() |> Enum.map(&elem(&1, 1))
      assert length(refs) == 12
      assert Enum.sort(refs) == Enum.sort(file.catalog["AF"])

      found =
        for ref <- refs, into: %{} do
          specification = specification(file, ref)
          {specification["UF"], contents(file, specification["EF"]["UF"])}
        end

      assert map_size(found) == 12
      assert Enum.sort(Map.values(found)) == Enum.sort(Map.values(expected))
    end
  end

  describe "what is written" do
    test "the name, type, relationship, description, size and date" do
      bytes =
        document()
        |> attach("prices.csv", @csv,
          description: "Price (list)",
          modified: ~U[2026-12-22 09:08:07Z]
        )
        |> Tincture.export()

      assert bytes =~ "/F (prices.csv) /UF (prices.csv) /Desc (Price \\(list\\))"
      assert bytes =~ "/AFRelationship /Supplement"
      assert bytes =~ "/Type /EmbeddedFile /Subtype /text#2Fcsv"
      assert bytes =~ "/Params << /Size #{byte_size(@csv)} /ModDate (D:20261222090807Z) >>"
    end

    test "the date is converted to UTC" do
      offset = %{~U[2026-12-22 09:00:00Z] | utc_offset: 3600, time_zone: "Etc/GMT-1"}

      assert document() |> attach("a", "", modified: offset) |> Tincture.export() =~
               "/ModDate (D:20261222080000Z)"
    end

    test "each relationship under its own name" do
      for {relationship, name} <- [
            source: "Source",
            data: "Data",
            alternative: "Alternative",
            supplement: "Supplement",
            unspecified: "Unspecified"
          ] do
        bytes = document() |> attach("a", "x", relationship: relationship) |> Tincture.export()
        assert bytes =~ "/AFRelationship /#{name} "
      end
    end

    test "no date, and the same bytes each time, when none is given" do
      pdf = attach(document())
      bytes = Tincture.export(pdf)

      refute bytes =~ "/ModDate"
      assert Tincture.export(pdf) == bytes
    end

    test "characters outside a MIME type's regular ones are escaped in the name" do
      bytes =
        document()
        |> attach("a", "x", mime_type: "application/vnd.a+b_c-d#e")
        |> Tincture.export()

      assert bytes =~ "/Subtype /application#2Fvnd.a+b_c-d#23e "
    end

    test "the name tree is in byte order of the strings written" do
      # ASCII names are written as they are; the rest as UTF-16BE after FE FF,
      # so they sort after ASCII. U+1F4C4 is the surrogate pair D83D DCC4 there,
      # which puts it before U+FF21, although its codepoint is the larger.
      names = ["b.txt", "\u{FF21}.txt", "a.txt", "\u{1F4C4}.txt", "B.txt", "\u00E9.txt"]
      bytes = names |> Enum.reduce(document(), &attach(&2, &1)) |> Tincture.export()

      [_, tree] = Regex.run(~r/\/EmbeddedFiles << \/Names \[(.*?)\]/, bytes)
      keys = Regex.scan(~r/(\(.*?\)|<.*?>) \d+ 0 R/, tree) |> Enum.map(&List.last/1)

      utf16 = fn text ->
        "<" <>
          Base.encode16(<<0xFE, 0xFF>> <> :unicode.characters_to_binary(text, :utf8, :utf16)) <>
          ">"
      end

      assert keys == [
               "(B.txt)",
               "(a.txt)",
               "(b.txt)",
               utf16.("\u00E9.txt"),
               utf16.("\u{1F4C4}.txt"),
               utf16.("\u{FF21}.txt")
             ]
    end

    test "contents of any bytes, and of none" do
      every_byte = for byte <- 0..255, into: "", do: <<byte>>

      for data <- ["", every_byte, "endstream\nendobj\n"], compress <- [true, false] do
        file = document() |> attach("a", data) |> read(compress: compress)
        [{_key, ref}] = name_tree(file)
        assert contents(file, specification(file, ref)["EF"]["F"]) == data
      end
    end

    test "compress: false writes the contents as they are" do
      refute document() |> attach() |> Tincture.export() =~ @csv
      assert document() |> attach() |> Tincture.export(compress: false) =~ @csv
    end

    test "a document that attaches nothing has neither catalog entry" do
      bytes = Tincture.export(document())
      refute bytes =~ "/EmbeddedFiles"
      refute bytes =~ "/AF "
    end
  end

  describe "refusals" do
    test "a name already attached" do
      assert_raise ArgumentError, ~r/"prices.csv" is already attached/, fn ->
        document() |> attach() |> attach()
      end
    end

    test "a name that is empty, a path, or holds a control character" do
      for name <- ["", " ", ".", "..", "a/b", "..\\b", "a\nb", "a\0", <<0xFF>>, :a, nil] do
        assert_raise ArgumentError, ~r/takes a file name/, fn -> attach(document(), name) end
      end
    end

    test "a missing :mime_type or :relationship" do
      assert_raise ArgumentError, ~r/needs :mime_type/, fn ->
        Tincture.attach_file(document(), "a", "x", relationship: :data)
      end

      assert_raise ArgumentError, ~r/needs :relationship.*:source, :data/, fn ->
        Tincture.attach_file(document(), "a", "x", mime_type: "text/csv")
      end
    end

    test "an invalid value of each option" do
      for {opts, message} <- [
            {[mime_type: "csv"], ~r/takes a :mime_type/},
            {[mime_type: "text/csv; charset=utf-8"], ~r/takes a :mime_type/},
            {[mime_type: "text/csv\n"], ~r/takes a :mime_type/},
            {[mime_type: :csv], ~r/takes a :mime_type/},
            {[relationship: :other], ~r/takes a :relationship/},
            {[relationship: "Data"], ~r/takes a :relationship/},
            {[description: 1], ~r/takes a string :description/},
            {[modified: ~D[2026-12-22]], ~r/takes a DateTime as :modified/}
          ] do
        assert_raise ArgumentError, message, fn -> attach(document(), "a", "x", opts) end
      end
    end

    test "contents that are not a binary" do
      assert_raise ArgumentError, ~r/contents as a binary/, fn ->
        attach(document(), "a", ["x"])
      end
    end

    test "an unknown option, naming the known ones" do
      assert_raise ArgumentError, ~r/unknown option :mimetype.*:mime_type/, fn ->
        attach(document(), "a", "x", mimetype: "text/csv")
      end
    end

    test "a call inside a form XObject" do
      assert_raise ArgumentError, ~r/attach_file\/4 was called inside the form_xobject/, fn ->
        Tincture.form_xobject(document(), "stamp", 10, 10, &attach/1)
      end
    end
  end

  describe "with the rest of the document" do
    setup do
      path = MeasurableFont.write!()
      on_exit(fn -> File.rm(path) end)
      {:ok, font: path}
    end

    defp archival(font, level) do
      Tincture.new()
      |> Tincture.register_ttf_font("Body", font)
      |> Tincture.set_metadata(title: "Record")
      |> Tincture.set_pdf_a(level)
      |> Tincture.set_font("Body", 12)
      |> Tincture.text_at(50, 700, "AB")
    end

    test "PDF/A-2 refuses it, naming the file, and PDF/A-3 does not", %{font: font} do
      assert [%{rule: :attached_file, message: message}] =
               font |> archival(:a2b) |> attach() |> Archival.violations()

      assert message =~ ~s("prices.csv")

      assert_raise ArgumentError, ~r/prices\.csv/, fn ->
        font |> archival(:a2b) |> attach() |> Tincture.export()
      end

      assert font |> archival(:a2b) |> Archival.violations() == []
      assert font |> archival(:a3b) |> attach() |> Archival.violations() == []
    end

    test "every object of the file is numbered once and none is lost", %{font: font} do
      file = font |> archival(:a3b) |> attach() |> attach("b.csv") |> read()
      bare = font |> archival(:a3b) |> read()

      assert map_size(file.objects) == map_size(bare.objects) + 4

      # Everything before the attachments keeps its number and its value.
      for {number, object} <- bare.objects, number not in [0, 1, map_size(bare.objects)] do
        assert file.objects[number].value == object.value
      end
    end

    test "encryption encrypts the contents and the name" do
      bytes =
        document()
        |> attach()
        |> Tincture.encrypt(user_password: "u", owner_password: "o")
        |> Tincture.export(compress: false)

      refute bytes =~ @csv
      refute bytes =~ "prices.csv"
      assert bytes =~ "/EmbeddedFiles"
    end
  end
end
