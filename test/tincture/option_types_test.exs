defmodule Tincture.OptionTypesTest do
  # Dialyzer reports a call that passes an option missing from the published
  # type, though the option is documented and works. So every option that a
  # function's documentation lists has to be in the type its spec names.
  use ExUnit.Case, async: true

  test "every documented option is in the option type of the function's spec" do
    {:ok, modules} = :application.get_key(:tincture, :modules)

    checked =
      for module <- modules,
          {:docs_v1, _, _, _, moduledoc, _, docs} <- [Code.fetch_docs(module)],
          moduledoc != :hidden,
          {{:function, name, arity}, _, _, %{"en" => doc}, _} <- docs,
          documented = documented_options(doc),
          documented != [],
          type = option_type(module, name, arity) do
        {{module, name, arity}, documented -- option_keys(type, module)}
      end

    assert Enum.reject(checked, fn {_function, missing} -> missing == [] end) == []

    # What it is for: these publish their options one by one.
    functions = Enum.map(checked, &elem(&1, 0))
    assert {Tincture.Layout.Box, :flow_text, 7} in functions
    assert {Tincture.Layout.Table, :render, 6} in functions
    assert {Tincture.Layout.Template, :render, 4} in functions
    assert {Tincture.Layout.Template, :render_document, 4} in functions
    assert {Tincture.Typography, :layout_paragraph, 3} in functions
    assert {Tincture.Typography.Hyphen, :hyphenate, 3} in functions
  end

  # The names that open an entry of a list: "* `:tag` and `:tag_as` — ...".
  defp documented_options(doc) do
    ~r/^ *\* ((?:`:\w+`(?:, | and )?)+)/m
    |> Regex.scan(doc, capture: :all_but_first)
    |> Enum.flat_map(fn [names] -> Regex.scan(~r/\w+/, String.replace(names, " and ", " ")) end)
    |> Enum.map(fn [name] -> String.to_atom(name) end)
  end

  # The last argument, if it is a list of a type of Tincture's own. The other
  # functions take a keyword(), which accepts any option.
  defp option_type(module, name, arity) do
    {:ok, specs} = Code.Typespec.fetch_specs(module)

    with {_function, [{:type, _, :fun, [{:type, _, :product, arguments}, _result]} | _]} <-
           List.keyfind(specs, {name, arity}, 0),
         {:type, _, :list, [type]} when elem(type, 0) in [:user_type, :remote_type] <-
           List.last(arguments) do
      type
    else
      _ -> nil
    end
  end

  defp option_keys({:user_type, _, name, _}, module),
    do: module |> type!(name) |> option_keys(module)

  defp option_keys({:remote_type, _, [{:atom, _, module}, {:atom, _, name}, _]}, _from),
    do: module |> type!(name) |> option_keys(module)

  defp option_keys({:type, _, :union, types}, module),
    do: Enum.flat_map(types, &option_keys(&1, module))

  defp option_keys({:type, _, :tuple, [{:atom, _, key}, _value]}, _module), do: [key]

  defp type!(module, name) do
    {:ok, types} = Code.Typespec.fetch_types(module)
    Enum.find_value(types, fn {_kind, {type, definition, _}} -> type == name && definition end)
  end
end
