defmodule Tincture.FacturxTest do
  @moduledoc """
  Tests for `Tincture.attach_facturx/3`.

  The metadata announces the invoice the document carries, so what matters is
  that the two agree: the profile, the file name and the version in the XMP
  against the XML and the file specification.
  """
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Tincture.Test.MeasurableFont
  alias Tincture.Test.PDFObjects

  @modified ~U[2026-12-22 09:00:00Z]
  @cii "urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100"
  @en16931 "urn:cen.eu:en16931:2017"

  # Guideline, fx:ConformanceLevel, file name, fx:Version, /AFRelationship.
  # Written out rather than read from the library: these are the
  # specification's values (Factur-X 1.10, chapters 6.2, 6.3 and 7.7).
  @profiles [
    {"urn:factur-x.eu:1p0:minimum", "MINIMUM", "factur-x.xml", "1.0", "Data"},
    {"urn:factur-x.eu:1p0:basicwl", "BASIC WL", "factur-x.xml", "1.0", "Data"},
    {"urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:basic", "BASIC", "factur-x.xml",
     "1.0", "Alternative"},
    {"urn:cen.eu:en16931:2017", "EN 16931", "factur-x.xml", "1.0", "Alternative"},
    {"urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:extended", "EXTENDED",
     "factur-x.xml", "1.0", "Alternative"},
    {"urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0", "XRECHNUNG",
     "xrechnung.xml", "3.0", "Alternative"}
  ]

  setup do
    path = MeasurableFont.write!()
    on_exit(fn -> File.rm(path) end)

    document =
      Tincture.new()
      |> Tincture.register_ttf_font("Body", path)
      |> Tincture.set_metadata(title: "Invoice")
      |> Tincture.set_pdf_a(:a3b)
      |> Tincture.set_font("Body", 12)
      |> Tincture.text_at(50, 700, "AB")

    {:ok, document: document}
  end

  defp invoice(guideline \\ @en16931) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <rsm:CrossIndustryInvoice xmlns:rsm="#{@cii}" xmlns:ram="urn:ram">
      <rsm:ExchangedDocumentContext>
        <ram:BusinessProcessSpecifiedDocumentContextParameter>
          <ram:ID>A1</ram:ID>
        </ram:BusinessProcessSpecifiedDocumentContextParameter>
        <ram:GuidelineSpecifiedDocumentContextParameter>
          <ram:ID>#{guideline}</ram:ID>
        </ram:GuidelineSpecifiedDocumentContextParameter>
      </rsm:ExchangedDocumentContext>
      <rsm:ExchangedDocument><ram:ID>R-1</ram:ID></rsm:ExchangedDocument>
    </rsm:CrossIndustryInvoice>
    """
  end

  defp attach(pdf, xml, opts \\ []),
    do: Tincture.attach_facturx(pdf, xml, Keyword.merge([modified: @modified], opts))

  defp level(pdf, xml) do
    [_, level] =
      Regex.run(~r|<fx:ConformanceLevel>(.*)</fx:|, pdf |> attach(xml) |> Tincture.export())

    level
  end

  describe "each profile" do
    test "the metadata, the file specification and the contents agree", %{document: document} do
      for {guideline, level, name, version, relationship} <- @profiles do
        xml = invoice(guideline)
        bytes = document |> attach(xml) |> Tincture.export()
        %{objects: objects, trailer: trailer} = PDFObjects.read(bytes)
        catalog = PDFObjects.resolve(trailer["Root"], objects)

        assert [ref] = catalog["AF"]
        assert [_key, ^ref] = catalog["Names"]["EmbeddedFiles"]["Names"]

        specification = PDFObjects.resolve(ref, objects)
        {:ref, stream} = specification["EF"]["UF"]
        assert PDFObjects.stream!(bytes, objects, stream, []) == xml
        assert bytes =~ "/F (#{name}) /UF (#{name}) /AFRelationship /#{relationship} "
        assert bytes =~ "/Subtype /text#2Fxml "
        assert bytes =~ "/ModDate (D:20261222090000Z)"

        assert bytes =~ "<fx:DocumentType>INVOICE</fx:DocumentType>"
        assert bytes =~ "<fx:DocumentFileName>#{name}</fx:DocumentFileName>"
        assert bytes =~ "<fx:Version>#{version}</fx:Version>"
        assert bytes =~ "<fx:ConformanceLevel>#{level}</fx:ConformanceLevel>"
      end
    end

    test "a relationship the profile allows is written, and any other raises",
         %{document: document} do
      allowed = %{
        "MINIMUM" => [:data],
        "BASIC WL" => [:data],
        "BASIC" => [:alternative, :source, :data],
        "EN 16931" => [:alternative, :source, :data],
        "EXTENDED" => [:alternative, :source, :data],
        "XRECHNUNG" => [:alternative]
      }

      for {guideline, level, _name, _version, _default} <- @profiles,
          relationship <- [:alternative, :source, :data, :supplement, :unspecified] do
        build = fn -> attach(document, invoice(guideline), relationship: relationship) end

        if relationship in allowed[level] do
          name = relationship |> Atom.to_string() |> String.capitalize()
          assert Tincture.export(build.()) =~ "/AFRelationship /#{name} "
        else
          assert_raise ArgumentError, ~r/the profile #{level} allows a :relationship/, build
        end
      end
    end
  end

  describe "the extension schema" do
    test "describes each property written, in the one bag PDF/UA's is in", %{document: document} do
      tagged =
        document
        |> Tincture.set_language("en")
        |> Tincture.add_page()
        |> Tincture.tag(:p, &Tincture.text_at(&1, 50, 700, "AB"))
        |> attach(invoice())
        |> Tincture.export()

      assert length(Regex.scan(~r/<pdfaExtension:schemas>/, tagged)) == 1

      assert Regex.scan(~r|<pdfaSchema:prefix>(.*)</pdfaSchema:prefix>|, tagged,
               capture: :all_but_first
             ) == [["pdfuaid"], ["fx"]]

      described = ~r|<pdfaProperty:name>(.*)</| |> Regex.scan(tagged) |> Enum.map(&List.last/1)
      written = ~r|<fx:(\w+)>| |> Regex.scan(tagged) |> Enum.map(&List.last/1)
      assert Enum.sort(described) == Enum.sort(["part" | written])
      assert length(written) == 4
    end

    test "is absent without an invoice, even under the invoice's file name",
         %{document: document} do
      bytes =
        document
        |> Tincture.attach_file("factur-x.xml", invoice(),
          mime_type: "text/xml",
          relationship: :data
        )
        |> Tincture.export()

      refute bytes =~ "fx:"
      refute bytes =~ "pdfaExtension"
    end
  end

  describe "reading the profile" do
    test "from any prefix, a default namespace, and any white space", %{document: document} do
      for xml <- [
            invoice(),
            String.replace(invoice(), ["rsm:", "ram:", ":rsm"], ""),
            String.replace(invoice(), "ram:", "a:"),
            String.replace(invoice(), ">#{@en16931}<", ">\r\n  #{@en16931}\t<"),
            String.replace(invoice(), "<ram:ID>urn", ~s(<ram:ID schemeID="x">urn)),
            String.replace(invoice(), ~s("), "'"),
            "\uFEFF" <> invoice()
          ] do
        assert level(document, xml) == "EN 16931"
      end
    end

    test "not from a comment, a CDATA section or a processing instruction",
         %{document: document} do
      [parameter] =
        Regex.run(
          ~r|<ram:Guideline.*</ram:GuidelineSpecifiedDocumentContextParameter>|s,
          invoice("urn:factur-x.eu:1p0:minimum")
        )

      for hidden <- ["<!-- #{parameter} -->", "<![CDATA[#{parameter}]]>", "<?x #{parameter}?>"] do
        xml = String.replace(invoice(), "<rsm:ExchangedDocument>", hidden <> "\\0")
        assert xml =~ "minimum"
        assert level(document, xml) == "EN 16931"
      end
    end

    test "raises on none, two, or one that is not known", %{document: document} do
      none = String.replace(invoice(), "Guideline", "Other")
      empty = invoice("")
      [context] = Regex.run(~r|<rsm:ExchangedDocumentContext>.*Context>|s, invoice())
      two = String.replace(invoice(), context, context <> context)

      for xml <- [none, two] do
        assert_raise ArgumentError, ~r/exactly one guideline/, fn -> attach(document, xml) end
      end

      for {xml, id} <- [{empty, ~s("")}, {invoice("urn:cen.eu:en16931:2017#x"), "2017#x"}] do
        error = assert_raise ArgumentError, fn -> attach(document, xml) end
        assert error.message =~ id
        assert error.message =~ "EXTENDED: urn:cen.eu:en16931:2017#conformant"
      end
    end

    test "raises on XML that is not a Cross Industry Invoice", %{document: document} do
      ubl = ~s(<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"/>)
      other_namespace = String.replace(invoice(), @cii, @cii <> "0")

      for xml <- [ubl, other_namespace, "", "not XML", :binary.copy(<<0>>, 10)] do
        assert_raise ArgumentError, ~r/takes a Cross Industry Invoice/, fn ->
          attach(document, xml)
        end
      end
    end

    test "raises on a document type declaration and an unclosed comment", %{document: document} do
      doctype = String.replace(invoice(), "?>\n", ~s(?>\n<!DOCTYPE x [<!ENTITY e "y">]>\n))

      assert_raise ArgumentError, ~r/document type declaration/, fn ->
        attach(document, doctype)
      end

      assert_raise ArgumentError, ~r/unclosed <!--/, fn ->
        attach(document, invoice() <> "<!--")
      end
    end

    test "with several megabytes embedded in the invoice", %{document: document} do
      block =
        "<ram:AttachmentBinaryObject>#{String.duplicate("QUJD", 1_500_000)}</ram:AttachmentBinaryObject>"

      xml = String.replace(invoice(), "</rsm:ExchangedDocument>", block <> "\\0")
      assert level(document, xml) == "EN 16931"
    end
  end

  describe "refusals" do
    test "a missing :modified, an invalid one, and an unknown option", %{document: document} do
      assert_raise ArgumentError, ~r/needs :modified/, fn ->
        Tincture.attach_facturx(document, invoice(), [])
      end

      assert_raise ArgumentError, ~r/takes a DateTime as :modified/, fn ->
        attach(document, invoice(), modified: "2026")
      end

      assert_raise ArgumentError, ~r/unknown option :profile.*:modified, :relationship/, fn ->
        attach(document, invoice(), profile: :basic)
      end

      assert_raise ArgumentError, ~r/invoice XML as a binary/, fn -> attach(document, nil) end
    end

    test "France's identifier for XML on its own, naming the one a PDF needs", %{
      document: document
    } do
      standalone = "urn:cen.eu:en16931:2017#conformant#urn.cpro.gouv.fr:1p0:extended-ctc-fr"
      in_a_pdf = "urn:cen.eu:en16931:2017#conformant#urn:factur-x.eu:1p0:extended"

      error =
        assert_raise ArgumentError, fn -> attach(document, invoice(standalone)) end

      assert error.message =~ inspect(standalone)
      assert error.message =~ "has to name EXTENDED, #{inspect(in_a_pdf)}"
      assert attach(document, invoice(in_a_pdf))
    end

    test "a second invoice, whichever call adds it", %{document: document} do
      xrechnung = invoice("urn:cen.eu:en16931:2017#compliant#urn:xeinkauf.de:kosit:xrechnung_3.0")
      file = [mime_type: "text/xml", relationship: :data]

      assert_raise ArgumentError, ~r/already attached/, fn ->
        document |> attach(invoice()) |> attach(invoice())
      end

      for build <- [
            fn -> document |> attach(invoice()) |> attach(xrechnung) end,
            fn ->
              document
              |> attach(xrechnung)
              |> Tincture.attach_file("factur-x.xml", "<a/>", file)
            end,
            fn ->
              document
              |> Tincture.attach_file("factur-x.xml", "<a/>", file)
              |> attach(xrechnung)
            end
          ] do
        assert_raise ArgumentError, ~r/exactly one invoice/, build
      end
    end

    test "a supporting file beside the invoice is allowed", %{document: document} do
      bytes =
        document
        |> attach(invoice())
        |> Tincture.attach_file("times.csv", "a",
          mime_type: "text/csv",
          relationship: :supplement
        )
        |> Tincture.export()

      assert bytes =~ "<fx:DocumentFileName>factur-x.xml</"
      assert bytes =~ "(times.csv)"
    end

    test "export, unless the document is PDF/A-3", %{document: document} do
      for level <- [:a3b, :a3u] do
        assert document |> Tincture.set_pdf_a(level) |> attach(invoice()) |> Tincture.export()
      end

      plain = Tincture.new() |> Tincture.text_at(50, 700, "x")

      for pdf <- [plain, Tincture.set_pdf_a(document, :a2b)] do
        assert_raise ArgumentError, ~r/has to be PDF\/A-3 .*BR-HYBRID-02/, fn ->
          pdf |> attach(invoice()) |> Tincture.export()
        end

        assert capture_log(fn ->
                 assert pdf |> attach(invoice()) |> Tincture.export(enforce: false) =~
                          "fx:Version"
               end) =~ "BR-HYBRID-02"
      end
    end

    test "a call inside a form XObject", %{document: document} do
      assert_raise ArgumentError, ~r/attach_facturx\/3 was called inside/, fn ->
        Tincture.form_xobject(document, "s", 10, 10, &attach(&1, invoice()))
      end
    end
  end
end
