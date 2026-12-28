defmodule Tincture.MixProject do
  use Mix.Project

  @version "0.5.12"
  @source_url "https://github.com/thatsme/tincture"

  def project do
    [
      app: :tincture,
      name: "Tincture",
      version: @version,
      description:
        "PDF generation with no runtime dependencies: Factur-X and ZUGFeRD electronic invoices, " <>
          "PDF/A and PDF/UA output checked with veraPDF in CI, Knuth-Plass line " <>
          "breaking, font embedding with subsetting, tables, forms, signatures and encryption.",
      elixir: "~> 1.16",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      source_url: @source_url,
      homepage_url: @source_url,
      docs: docs(),
      package: package(),
      deps: deps(),
      aliases: aliases(),
      test_coverage: [tool: ExCoveralls],
      dialyzer: [
        plt_file: {:no_warn, "priv/plts/dialyzer.plt"},
        plt_add_apps: [:mix, :ex_unit],
        ignore_warnings: ".dialyzer_ignore.exs",
        list_unused_filters: true,
        # :underspecs is deliberately omitted. It flags every public spec that is
        # broader than the inferred success typing (e.g. `map()` for an image
        # metadata map), which is noise rather than signal on a library API.
        flags: [:error_handling, :extra_return, :missing_return]
      ]
    ]
  end

  def cli do
    [
      preferred_envs: [
        coveralls: :test,
        "coveralls.detail": :test,
        "coveralls.html": :test,
        "coveralls.github": :test,
        check: :test
      ]
    ]
  end

  # Test-only fixtures live in test/support so they compile once rather than
  # being required from test_helper.exs, which Elixir 1.19 warns about.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      # OTP applications, not third-party dependencies: :crypto for encryption
      # and digests, :public_key for parsing certificates and RSA signing.
      extra_applications: [:logger, :xmerl, :crypto, :public_key],
      mod: {Tincture.Application, []}
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # Optional on purpose: Tincture has no required runtime dependencies, and
      # with :telemetry absent every event call compiles away. See
      # `Tincture.Telemetry`.
      {:telemetry, "~> 1.0", optional: true},
      {:ex_doc, "~> 0.31", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:excoveralls, "~> 0.18", only: :test, runtime: false}
    ]
  end

  # `mix check` runs every gate CI runs, in the same order.
  defp aliases do
    [
      examples: [
        "run examples/gradient.exs",
        "run examples/invoice.exs",
        "run examples/form.exs",
        "run examples/accessible.exs",
        "run examples/hyphenated.exs",
        "run examples/compliant.exs",
        "run examples/archival.exs",
        "run examples/archival_form.exs",
        "run examples/tagged_form.exs",
        "run examples/signed.exs",
        "run examples/signed_archival.exs",
        "run examples/telemetry.exs",
        "run examples/remote_links.exs",
        "run examples/stamp.exs",
        "run examples/attached_files.exs",
        "run examples/facturx.exs"
      ],
      check: [
        "format --check-formatted",
        "cmd elixir scripts/check_absolute_paths.exs --self-test",
        "cmd elixir scripts/check_absolute_paths.exs",
        "cmd elixir scripts/check_line_endings.exs --self-test",
        "cmd elixir scripts/check_line_endings.exs",
        "compile --force --warnings-as-errors",
        "credo --strict",
        "dialyzer",
        "coveralls"
      ]
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{
        "GitHub" => @source_url,
        "Changelog" => "#{@source_url}/blob/main/CHANGELOG.md",
        "erlguten (Joe Armstrong)" => "https://github.com/CarlWright/NGerlguten"
      },
      maintainers: ["thatsme"],
      # priv subdirectories listed individually so priv/plts — the generated
      # Dialyzer PLT, 3.2 MB of build artefact — cannot ride along. hex.build
      # packages from the filesystem, so .gitignore does not exclude it.
      files: [
        "lib",
        "priv/standard_fonts",
        "priv/hyphen",
        "priv/showcase",
        "mix.exs",
        "README.md",
        "CHANGELOG.md",
        "ROADMAP.md",
        "LICENSE",
        "NOTICE"
      ]
    ]
  end

  defp docs do
    [
      main: "Tincture",
      extras: [
        "README.md",
        "docs/guides/electronic-invoices.md",
        "docs/guides/many-documents.md",
        "docs/architecture.md",
        "CHANGELOG.md",
        "ROADMAP.md",
        "NOTICE",
        "LICENSE"
      ],
      groups_for_extras: [
        Guides: [
          "docs/guides/electronic-invoices.md",
          "docs/guides/many-documents.md",
          "docs/architecture.md"
        ]
      ],
      source_ref: "v#{@version}",
      source_url: @source_url,
      # Mermaid is rendered client-side; ExDoc ships no diagram support itself.
      # HexDocs replaces a page's content without loading it again, so the
      # diagrams are drawn on ExDoc's own event, which follows each page.
      before_closing_body_tag: &before_closing_body_tag/1,
      groups_for_modules: [
        Layout: [
          Tincture.Layout.Template,
          Tincture.Layout.Box,
          Tincture.Layout.Table
        ],
        Typography: [
          Tincture.Typography,
          Tincture.Typography.RichText,
          Tincture.Typography.Hyphen
        ],
        # The font layer is public because a caller may legitimately want to
        # inspect a font without generating a PDF, and because each module
        # documents one on-disk format.
        "Font formats": [
          Tincture.Font.Binary,
          Tincture.Font.CFF,
          Tincture.Font.TTF,
          Tincture.Font.TTF.Cmap,
          Tincture.Font.TTF.Glyf,
          Tincture.Font.TTF.Name,
          Tincture.Font.UnicodeRanges,
          Tincture.Font.OpenType.Common,
          Tincture.Font.OpenType.GPOS,
          Tincture.Font.OpenType.GSUB
        ],
        "PDF internals": [
          Tincture.PDF,
          Tincture.PDF.Object,
          Tincture.PDF.Serialize,
          Tincture.PDF.FontEmbed
        ]
      ]
    ]
  end

  defp before_closing_body_tag(:html) do
    """
    <script defer src="https://cdn.jsdelivr.net/npm/mermaid@10.9.5/dist/mermaid.min.js"
      integrity="sha384-enVdc7lTHDGtpROV85t9+VqPC2EyyB0hsRD0MrvQnHUsHmTHIz2D8SPP4EnBkstH"
      crossorigin="anonymous"></script>
    <script>
      let mermaidReady = false;

      window.addEventListener("exdoc:loaded", () => {
        if (!mermaidReady) {
          mermaid.initialize({
            startOnLoad: false,
            theme: document.body.className.includes("dark") ? "dark" : "default"
          });
          mermaidReady = true;
        }

        let id = 0;
        for (const code of document.querySelectorAll("pre code.mermaid")) {
          const pre = code.parentElement;
          const graph = document.createElement("div");
          mermaid.render("mermaid-graph-" + id++, code.textContent).then(({svg}) => {
            graph.innerHTML = svg;
            pre.replaceWith(graph);
          });
        }
      });
    </script>
    """
  end

  defp before_closing_body_tag(_format), do: ""
end
