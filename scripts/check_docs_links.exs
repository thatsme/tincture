# Fails when a link in the built documentation leads to a page or a heading
# that is not there. ExDoc warns about a missing page or function, and not
# about a missing heading. From the repository root:
#
#     mix docs --warnings-as-errors --output tmp/docs-check
#     elixir scripts/check_docs_links.exs tmp/docs-check

defmodule CheckDocsLinks do
  @entities [{"&quot;", "\""}, {"&#39;", "'"}, {"&lt;", "<"}, {"&gt;", ">"}, {"&amp;", "&"}]

  def run(dir) do
    pages =
      for path <- Path.wildcard(Path.join(dir, "*.html")), into: %{} do
        {Path.basename(path), File.read!(path)}
      end

    if pages == %{}, do: abort("no pages in #{dir}")

    ids = Map.new(pages, fn {page, html} -> {page, MapSet.new(values(html, ~r/\bid="([^"]+)"/))} end)

    links =
      for {page, html} <- pages,
          link <- values(html, ~r/<a\s[^>]*?href="([^"]+)"/),
          not Regex.match?(~r{^([a-z][a-z0-9+.-]*:|//)}i, link),
          do: {page, link}

    broken = links |> Enum.uniq() |> Enum.reject(&found?(&1, dir, ids)) |> Enum.sort()
    for {page, link} <- broken, do: IO.puts("BROKEN  #{page}: #{link}")

    IO.puts("#{map_size(pages)} pages, #{length(links)} links inside them, #{length(broken)} broken")
    if links == [] or broken != [], do: System.halt(1)
  end

  defp found?({page, link}, dir, ids) do
    uri = URI.parse(link)
    target = if uri.path in [nil, ""], do: page, else: URI.decode(uri.path)

    File.exists?(Path.join(dir, target)) and
      (uri.fragment in [nil, ""] or not Map.has_key?(ids, target) or
         URI.decode(uri.fragment) in ids[target])
  end

  defp values(html, pattern) do
    for [_, value] <- Regex.scan(pattern, html) do
      Enum.reduce(@entities, value, fn {entity, char}, text -> String.replace(text, entity, char) end)
    end
  end

  defp abort(message) do
    IO.puts(message)
    System.halt(1)
  end
end

case System.argv() do
  [dir] -> CheckDocsLinks.run(dir)
  _ -> IO.puts("usage: elixir scripts/check_docs_links.exs <docs folder>") && System.halt(1)
end
