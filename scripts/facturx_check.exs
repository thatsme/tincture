# Validates electronic invoices with Mustang: examples/output/facturx.pdf, and
# one PDF for each other profile, built from test/fixtures/invoices/ into
# tmp/facturx_check/profiles/.
#
#     mix run scripts/facturx_check.exs              check every profile
#     mix run scripts/facturx_check.exs --self-test  prove the check can fail
#
# veraPDF checks the PDF. Mustang checks the hybrid as a whole: that it is
# PDF/A-3, that the metadata announces the invoice, and that the XML follows
# its profile's schema and the business rules of EN 16931, sums included. It
# runs in a container (scripts/compose.yaml), so this needs Docker. What it
# accepts and should not is scripts/invoice_check.py's to find.
#
# Warnings fail the check, and so does any notice not in @notices.
#
# The self-test breaks the invoice several ways, one at a time, and requires
# Mustang to reject every copy. It works on the example built uncompressed,
# where the XML can be edited in place, and requires that build to be accepted
# first: a copy may only be rejected for the fault put into it. veraPDF then
# reads the same copies, and has to accept all but the one whose fault is in
# the PDF. Three more faults have to be accepted by both: the README says what
# each tool sees, and this keeps it true.

defmodule Tincture.FacturxCheck do
  @compose ["compose", "-f", "scripts/compose.yaml"]
  @example "examples/output/facturx.pdf"
  @uncompressed "tmp/examples-uncompressed/facturx.pdf"
  @work "tmp/facturx_check"
  @profiles "tmp/facturx_check/profiles"
  @fixtures "test/fixtures/invoices"

  # Mustang also tries an EN 16931 or BASIC invoice from a German seller
  # against XRechnung's rules, and reports what it lacks as notices. These are
  # expected: neither invoice claims to be an XRechnung.
  @notices ~w(PEPPOL-EN16931-R001 PEPPOL-EN16931-R010 PEPPOL-EN16931-R020
              BR-DE-2 BR-DE-15 BR-DE-21)

  # Each fault: what to replace, and how many times it is in the file. Every
  # replacement is as long as what it replaces, so the file's offsets hold.
  @faults [
    {"wrong total", "<ram:GrandTotalAmount>2023.00<", "<ram:GrandTotalAmount>2023.01<", 1},
    {"no invoice number", "<ram:ID>NGI-2026-0418</ram:ID>", :blank, 1},
    {"level not in the standard", ">EN 16931</fx:", ">COMFORTS</fx:", 1},
    {"file name differs from the metadata", ">factur-x.xml</fx:", ">factur-y.xml</fx:", 1},
    {"no version in the metadata", "<fx:Version>1.0</fx:Version>", :blank, 1},
    {"attachment under another name", "(factur-x.xml)", "(factur-y.xml)", 3},
    {"not associated with the document", "/AF [", "/XX [", 1}
  ]

  # The one of them that breaks PDF/A itself.
  @pdf_fault "not associated with the document"

  # Faults Mustang accepts, which scripts/invoice_check.py is there to find.
  # Should a new version reject one, this fails, and the README is out of date.
  @unseen [
    {"another profile in the metadata", ">EN 16931</fx:", ">EXTENDED</fx:", 1},
    {"another relationship", "/AFRelationship /Alternative", "/AFRelationship /Supplement ", 1}
  ]

  def main([]) do
    build_image!()
    invoices = [@example | build_profiles()]

    invoices
    |> validate_all()
    |> Enum.zip_with(invoices, fn result, path -> report(path, result, true) end)
    |> Enum.all?()
  end

  def main(["--self-test"]) do
    build_image!()
    build_uncompressed()
    File.mkdir_p!(@work)

    copies =
      [{"undamaged", @uncompressed, true}, other_page()] ++
        Enum.map(@faults, &broken_copy!(&1, false)) ++
        Enum.map(@unseen, &broken_copy!(&1, true))

    copies
    |> Enum.map(fn {_name, path, _valid?} -> path end)
    |> validate_all()
    |> Enum.zip_with(copies, fn result, {name, _path, valid?} ->
      report("self-test, #{name}", result, valid?)
    end)
    |> Enum.all?()
    |> Kernel.and(verapdf_sees_only_the_pdf(copies))
  end

  def main(_arguments) do
    IO.puts(:stderr, "usage: mix run scripts/facturx_check.exs [--self-test]")
    false
  end

  # One run reads every copy, and prints a line for each.
  defp verapdf_sees_only_the_pdf(copies) do
    paths = Enum.map(copies, fn {_name, path, _valid?} -> path end)
    arguments = ["run", "--rm", "-T", "verapdf", "--flavour", "3b", "--format", "text" | paths]
    {output, _status} = System.cmd("docker", @compose ++ arguments, stderr_to_stdout: true)

    copies
    |> Enum.map(fn {name, path, _valid?} ->
      expected = if name == @pdf_fault, do: "FAIL", else: "PASS"

      verdict =
        case Regex.run(~r/^(PASS|FAIL) \S*#{Regex.escape(path)} /m, output) do
          [_, verdict] -> verdict
          nil -> raise "veraPDF gave no verdict on #{path}:\n#{output}"
        end

      result = if verdict == expected, do: "PASS", else: "FAIL"
      IO.puts("#{result}  self-test, #{name}, in veraPDF at 3b: #{verdict}")
      verdict == expected
    end)
    |> Enum.all?()
  end

  # Three at a time: each is a Java process of up to 1 GB.
  defp validate_all(paths) do
    paths
    |> Task.async_stream(&validate/1, max_concurrency: 3, timeout: :infinity)
    |> Enum.map(fn {:ok, result} -> result end)
  end

  # Nothing on the page but a title: what is checked here is the XML and what
  # announces it.
  defp build_profiles do
    File.mkdir_p!(@profiles)

    for xml <- Path.wildcard(Path.join(@fixtures, "*.xml")) do
      path = Path.join(@profiles, Path.basename(xml, ".xml") <> ".pdf")

      build!(path, File.read!(xml), "Invoice")
      path
    end
  end

  # The example's XML behind a page that shows another invoice.
  defp other_page do
    [xml] =
      Regex.run(
        ~r/<\?xml version="1.0" encoding="UTF-8"\?>\s*<rsm:.*<\/rsm:CrossIndustryInvoice>/s,
        File.read!(@uncompressed)
      )

    path = Path.join(@work, "another-page.pdf")
    build!(path, xml, "Invoice OTHER-1. Total due: 9999.99 EUR")
    {"another total on the page", path, true}
  end

  defp build!(path, xml, text) do
    Tincture.new()
    |> Tincture.set_metadata(title: "Invoice")
    |> Tincture.set_language("en")
    |> Tincture.set_pdf_a(:a3b)
    |> Tincture.register_ttf_font("Body", "examples/fonts/LiberationSans-Regular.ttf")
    |> Tincture.set_font("Body", 12)
    |> Tincture.text_at(56, 760, text)
    |> Tincture.attach_facturx(xml, modified: ~U[2026-12-22 09:00:00Z])
    |> Tincture.save(path)
  end

  defp report(name, {valid?, output}, expected?) do
    verdict =
      case {valid?, Regex.run(~r/<fired>(\d+)</, output)} do
        {true, [_, rules]} -> "accepted, #{rules} invoice rules run"
        {true, nil} -> "accepted"
        {false, _rules} -> "rejected"
      end

    IO.puts("#{if valid? == expected?, do: "PASS", else: "FAIL"}  #{name}: #{verdict}")
    if expected? and not valid?, do: IO.puts(output)
    valid? == expected?
  end

  defp build_image! do
    {output, status} =
      System.cmd("docker", @compose ++ ["build", "-q", "mustang"], stderr_to_stdout: true)

    if status != 0, do: raise("the Mustang image cannot be built:\n#{output}")
  end

  defp validate(path) do
    {output, status} =
      System.cmd("docker", @compose ++ ["run", "--rm", "-T", "mustang", path],
        stderr_to_stdout: true
      )

    # A verdict each on the PDF, the XML and the file. The file's, and the exit
    # status, follow the XML alone: Mustang 2.27.0 reports a wrong file name in
    # the metadata as an error, calls the PDF invalid, and still exits 0. So
    # all three have to be valid, with no error reported. A run that crashed
    # has no verdict, and is a failure of the check rather than of the file.
    case Regex.scan(~r/<summary status="(\w+)"/, output, capture: :all_but_first) do
      [] ->
        raise "Mustang gave no verdict on #{path}:\n#{output}"

      verdicts ->
        {status == 0 and verdicts == List.duplicate(["valid"], 3) and
           not String.contains?(output, ["<error", "<warning"]) and
           unexpected_notices(output) == [], output}
    end
  end

  defp unexpected_notices(output) do
    for [notice] <- Regex.scan(~r/<notice.*?<\/notice>/s, output),
        not Enum.any?(@notices, &String.contains?(notice, "[ID #{&1}]")),
        do: notice
  end

  defp build_uncompressed do
    System.put_env("TINCTURE_EXAMPLES_UNCOMPRESSED", "1")
    Code.require_file("examples/facturx.exs")
  end

  defp broken_copy!({name, old, new, count}, accepted?) do
    new = if new == :blank, do: String.duplicate(" ", byte_size(old)), else: new
    bytes = File.read!(@uncompressed)

    if length(:binary.matches(bytes, old)) != count or byte_size(new) != byte_size(old) do
      raise "self-test: #{inspect(old)} has to be in the example #{count} time(s), " <>
              "and its replacement as long"
    end

    path = Path.join(@work, String.replace(name, " ", "-") <> ".pdf")
    File.write!(path, :binary.replace(bytes, old, new, [:global]))
    {name, path, accepted?}
  end
end

unless Tincture.FacturxCheck.main(System.argv()), do: System.halt(1)
