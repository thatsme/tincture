# Builds the Hex package and uses it from a new project.
#
#     mix run scripts/check_package.exs
#     mix run scripts/check_package.exs --self-test
#
# Every other check runs on the repository, where every file is present. A
# file missing from `files:` in mix.exs passes all of them, and is missing
# only for those who install the release. So this unpacks the package, as Hex
# would publish it, into tmp/package/, and checks that:
#
#   1. it holds exactly the tracked files `files:` names, and none from a
#      directory that does not ship;
#   2. a new project with the package as its only dependency compiles it with
#      no warnings, so without the optional :telemetry;
#   3. scripts/package_probe.exs prints the same in that project as it does in
#      the repository.
#
# --self-test checks the checker: with files removed from a copy of the
# package, and others added, 1 and 3 each have to fail.
#
# Nothing is published, and no Hex account is needed.

defmodule Tincture.PackageCheck do
  @work "tmp/package"
  @package "tmp/package/tincture"
  @not_shipped ~w(examples/ docs/ test/ scripts/ tmp/ .github/ priv/plts/)

  # Written by `mix hex.build`, not taken from the repository.
  @generated ["hex_metadata.config"]

  def main([]) do
    build()

    finish(
      list_problems(@package) ++ use_problems(@package, "consumer"),
      "the package holds the files it should, and works from a new project"
    )
  end

  def main(["--self-test"]) do
    build()
    finish(self_test_problems(), "a package with files missing or added fails the check")
  end

  def main(_other) do
    finish(["usage: mix run scripts/check_package.exs [--self-test]"], "")
  end

  defp finish([], passed), do: IO.puts("PASS  #{passed}")

  defp finish(problems, _passed) do
    Enum.each(problems, &IO.puts(:stderr, "FAIL  #{&1}"))
    System.halt(1)
  end

  defp build do
    File.rm_rf!(@work)
    {output, status} = mix(["hex.build", "--unpack", "--output", @package], ".")
    if status != 0, do: finish(["mix hex.build failed:\n#{output}"], "")
  end

  ## The files

  defp list_problems(package) do
    expected = MapSet.new(tracked_files())
    packaged = MapSet.new(files_in(package) -- @generated)

    missing = for file <- MapSet.difference(expected, packaged), do: "not in the package: #{file}"
    extra = for file <- MapSet.difference(packaged, expected), do: "not a tracked file: #{file}"

    # `files:` decides what is expected, so it is not trusted to exclude these.
    unwanted =
      for file <- packaged,
          String.starts_with?(file, @not_shipped),
          do: "should not ship: #{file}"

    Enum.sort(missing ++ extra ++ unwanted)
  end

  defp tracked_files do
    {listed, 0} =
      System.cmd("git", ["ls-files", "-z", "--" | Mix.Project.config()[:package][:files]])

    String.split(listed, <<0>>, trim: true)
  end

  defp files_in(directory) do
    for path <- Path.wildcard(Path.join(directory, "**"), match_dot: true),
        File.regular?(path),
        do: Path.relative_to(path, directory)
  end

  ## Using it

  defp use_problems(package, name) do
    {compiled, compile_status} = new_project(package, name)

    cond do
      compile_status != 0 -> ["a new project cannot compile the package:\n#{compiled}"]
      compiled =~ "warning:" -> ["the package compiles with warnings:\n#{compiled}"]
      true -> compare_probes(name)
    end
  end

  defp new_project(package, name) do
    project = Path.join(@work, name)
    File.mkdir_p!(Path.join(project, "lib"))

    File.write!(Path.join(project, "mix.exs"), """
    defmodule Consumer.MixProject do
      use Mix.Project

      def project do
        [app: :consumer, version: "0.1.0", deps: [{:tincture, path: #{inspect(Path.expand(package))}}]]
      end
    end
    """)

    mix(["do", "deps.get", "+", "compile"], project)
  end

  defp compare_probes(name) do
    probe = [Path.expand("scripts/package_probe.exs"), Path.expand("examples/fonts")]
    here = Task.async(fn -> mix(["run" | probe], ".") end)
    {there, status} = mix(["run" | probe], Path.join(@work, name))
    {here, 0} = Task.await(here, :infinity)

    cond do
      status != 0 ->
        ["the probe fails on the package:\n#{there}"]

      not (here =~ "probe finished") ->
        ["the probe did not finish on the repository:\n#{here}"]

      lines(here) != lines(there) ->
        ["the probe differs.\nrepository:\n#{here}\npackage:\n#{there}"]

      true ->
        []
    end
  end

  # Logger and compiler output is not the probe's.
  defp lines(output), do: for("probe " <> _ = line <- String.split(output, ~r/\R/), do: line)

  # Production, as an installed release runs, and with nothing of this
  # project's build passed on.
  defp mix(arguments, directory) do
    unset = for name <- ~w(MIX_EXS MIX_BUILD_PATH MIX_BUILD_ROOT MIX_DEPS_PATH), do: {name, nil}

    System.cmd(System.find_executable("mix"), arguments,
      cd: directory,
      env: [{"MIX_ENV", "prod"} | unset],
      stderr_to_stdout: true
    )
  end

  ## Self-test

  defp self_test_problems do
    broken = Path.join(@work, "broken")
    File.cp_r!(@package, broken)
    File.rm_rf!(Path.join(broken, "priv/standard_fonts"))
    File.mkdir_p!(Path.join(broken, "priv/plts"))
    File.write!(Path.join(broken, "priv/plts/dialyzer.plt"), "")

    listed = list_problems(broken)

    expected = [
      {"an undamaged package is reported", list_problems(@package) == []},
      {"a missing file is not reported",
       "not in the package: priv/standard_fonts/eg_font_1.erl" in listed},
      {"an added file is not reported", "not a tracked file: priv/plts/dialyzer.plt" in listed},
      {"a file that must not ship is not reported",
       "should not ship: priv/plts/dialyzer.plt" in listed},
      {"the probe passes without the standard fonts",
       match?(["the probe fails on the package" <> _], use_problems(broken, "broken_consumer"))}
    ]

    for {problem, false} <- expected, do: problem
  end
end

Tincture.PackageCheck.main(System.argv())
