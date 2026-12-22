# Validates the electronic invoice, examples/output/facturx.pdf, with Mustang.
#
#     mix run scripts/facturx_check.exs              check the example
#     mix run scripts/facturx_check.exs --self-test  prove the check can fail
#
# veraPDF checks the PDF. Mustang checks the hybrid as a whole: that it is
# PDF/A-3, that the metadata announces the invoice, and that the XML follows
# its profile's schema and the business rules of EN 16931, sums included. It
# runs in a container (scripts/compose.yaml), so this needs Docker.
#
# The self-test breaks the invoice several ways, one at a time, and requires
# Mustang to reject every copy. It works on the example built uncompressed,
# where the XML can be edited in place, and requires that build to be accepted
# first: a copy may only be rejected for the fault put into it.

defmodule Tincture.FacturxCheck do
  @compose ["compose", "-f", "scripts/compose.yaml"]
  @example "examples/output/facturx.pdf"
  @uncompressed "tmp/examples-uncompressed/facturx.pdf"
  @work "tmp/facturx_check"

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

  def main([]) do
    build_image!()
    report("#{@example}, in Mustang", validate(@example), true)
  end

  def main(["--self-test"]) do
    build_image!()
    build_uncompressed()
    File.mkdir_p!(@work)

    copies = [{"undamaged", @uncompressed, true} | Enum.map(@faults, &broken_copy!/1)]

    # Three at a time: each is a Java process of up to 1 GB.
    copies
    |> Task.async_stream(fn {_name, path, _valid?} -> validate(path) end,
      max_concurrency: 3,
      timeout: :infinity
    )
    |> Enum.zip_with(copies, fn {:ok, result}, {name, _path, valid?} ->
      report("self-test, #{name}", result, valid?)
    end)
    |> Enum.all?()
  end

  def main(_arguments) do
    IO.puts(:stderr, "usage: mix run scripts/facturx_check.exs [--self-test]")
    false
  end

  defp report(name, {valid?, output}, expected?) do
    verdict = if valid?, do: "accepted", else: "rejected"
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
           not String.contains?(output, "<error"), output}
    end
  end

  defp build_uncompressed do
    System.put_env("TINCTURE_EXAMPLES_UNCOMPRESSED", "1")
    Code.require_file("examples/facturx.exs")
  end

  defp broken_copy!({name, old, new, count}) do
    new = if new == :blank, do: String.duplicate(" ", byte_size(old)), else: new
    bytes = File.read!(@uncompressed)

    if length(:binary.matches(bytes, old)) != count or byte_size(new) != byte_size(old) do
      raise "self-test: #{inspect(old)} has to be in the example #{count} time(s), " <>
              "and its replacement as long"
    end

    path = Path.join(@work, String.replace(name, " ", "-") <> ".pdf")
    File.write!(path, :binary.replace(bytes, old, new, [:global]))
    {name, path, false}
  end
end

unless Tincture.FacturxCheck.main(System.argv()), do: System.halt(1)
