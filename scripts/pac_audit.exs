# Collects the PDF/UA documents that have changed since PAC last audited them.
#
#     elixir scripts/pac_audit.exs
#
# PAC has no command line, so the audit itself is manual. This finds what it
# has to cover. For each document in scripts/pac_audits.tsv it compares the
# file at HEAD with the file at the audited commit, and copies each one that
# differs, as committed at HEAD, to tmp/pac/<commit>/. PAC's reports are saved
# to the same directory. With nothing changed, nothing is written and no audit
# is needed.
#
# Committed files are compared, not the working tree: regenerating
# signed_archival.pdf changes its signature every time, and an audit cites a
# commit. A changed PDF that is not committed yet is reported.
#
# The documents listed must be exactly those the CI workflow validates as
# PDF/UA-1, so a new one cannot be left out of the audits unnoticed.
#
# It exits 0 whether or not an audit is due, and 1 when the list is wrong or
# an audited commit cannot be read, as in a shallow clone. Nothing in tmp/pac
# is ever deleted.
#
# Plain Elixir with no dependencies, like scripts/check_absolute_paths.exs.

defmodule Tincture.PacAudit do
  @audits "scripts/pac_audits.tsv"
  @workflow ".github/workflows/ci.yml"

  def main([]) do
    audits = audits()

    case list_problems(audits) ++ Enum.flat_map(audits, &commit_problems/1) do
      [] ->
        warn_uncommitted(audits)
        collect(Enum.reject(audits, &as_audited?/1), audits)

      problems ->
        Enum.each(problems, &IO.puts(:stderr, &1))
        System.halt(1)
    end
  end

  def main(_args) do
    IO.puts(:stderr, "usage: elixir scripts/pac_audit.exs")
    System.halt(2)
  end

  defp audits do
    for line <- @audits |> File.read!() |> String.split("\n"),
        line != "" and not String.starts_with?(line, "#") do
      [file, commit, date, version] = String.split(line, "\t")
      %{file: file, commit: commit, date: date, version: version}
    end
  end

  defp list_problems(audits) do
    listed = Enum.map(audits, & &1.file)

    validated =
      for [_, name] <- Regex.scan(~r/^ *ua1 (.+)$/m, File.read!(@workflow)),
          do: "examples/output/#{name}.pdf"

    Enum.map(validated -- listed, &"#{&1}: validated as PDF/UA-1 in CI, not in #{@audits}") ++
      Enum.map(listed -- validated, &"#{&1}: in #{@audits}, not validated as PDF/UA-1 in CI")
  end

  # A document no PAC audit has looked at yet has "-" for its commit.
  defp commit_problems(%{file: file, commit: commit}) do
    for revision <- [commit, "HEAD"] -- ["-"],
        blob(revision, file) == nil,
        do: "#{file}: cannot be read at #{revision}"
  end

  defp as_audited?(%{commit: "-"}), do: false
  defp as_audited?(audit), do: blob("HEAD", audit.file) == blob(audit.commit, audit.file)

  defp warn_uncommitted(audits) do
    case git(["status", "--porcelain", "--" | Enum.map(audits, & &1.file)]) do
      {"", 0} -> :ok
      {changes, 0} -> IO.puts("Not committed, so not looked at:\n#{changes}")
    end
  end

  defp collect([], audits) do
    IO.puts("No PAC audit is due: all #{length(audits)} documents are as audited.")
  end

  defp collect(changed, audits) do
    {head, 0} = git(["rev-parse", "--short", "HEAD"])
    directory = Path.join("tmp/pac", String.trim(head))
    File.mkdir_p!(directory)

    IO.puts("#{length(changed)} of #{length(audits)} documents have no audit of the file as it is:")

    for %{file: file} = audit <- changed do
      {bytes, 0} = git(["cat-file", "blob", blob("HEAD", file)])
      File.write!(Path.join(directory, Path.basename(file)), bytes)
      sha256 = Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)

      IO.puts("""
        #{Path.basename(file)}
          last audit  #{last_audit(audit)}
          sha256      #{sha256}\
      """)
    end

    IO.puts("""

    Copied to #{directory}. Open each in PAC and save its report there.
    Once the results are recorded in the docs, update #{@audits}.\
    """)
  end

  defp last_audit(%{commit: "-"}), do: "never"
  defp last_audit(audit), do: "#{audit.date}, PAC #{audit.version}, at #{audit.commit}"

  defp blob(revision, file) do
    case git(["rev-parse", "--verify", "--quiet", "#{revision}:#{file}"]) do
      {hash, 0} -> String.trim(hash)
      {_output, _status} -> nil
    end
  end

  defp git(args), do: System.cmd("git", args)
end

Tincture.PacAudit.main(System.argv())
