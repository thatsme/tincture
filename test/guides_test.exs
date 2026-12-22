defmodule Tincture.GuidesTest do
  @moduledoc """
  Runs the code in the guides, so a sample that stops working fails here.

  Each Elixir block is complete: it reads `invoice.xml` and `Body.ttf`, and
  writes `invoice.pdf`. Only those three paths are changed, to a temporary
  directory.
  """
  use ExUnit.Case, async: true

  @font "examples/fonts/LiberationSans-Regular.ttf"
  @guide "docs/guides/electronic-invoices.md"
  @external_resource @guide

  @blocks ~r/^```elixir\n(.*?)^```$/ms
          |> Regex.scan(File.read!(@guide), capture: :all_but_first)
          |> List.flatten()

  @invoice """
  <rsm:CrossIndustryInvoice
      xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100"
      xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100">
    <rsm:ExchangedDocumentContext>
      <ram:GuidelineSpecifiedDocumentContextParameter>
        <ram:ID>urn:cen.eu:en16931:2017</ram:ID>
      </ram:GuidelineSpecifiedDocumentContextParameter>
    </rsm:ExchangedDocumentContext>
  </rsm:CrossIndustryInvoice>
  """

  test "the guide has code to run" do
    assert length(@blocks) == 2
  end

  for {block, index} <- Enum.with_index(@blocks, 1) do
    test "electronic invoices, sample #{index}" do
      directory = Path.join(System.tmp_dir!(), "guide-#{System.unique_integer([:positive])}")
      File.mkdir_p!(directory)
      on_exit(fn -> File.rm_rf!(directory) end)

      output = Path.join(directory, "invoice.pdf")
      File.write!(Path.join(directory, "invoice.xml"), @invoice)

      unquote(block)
      |> String.replace(~s("invoice.xml"), inspect(Path.join(directory, "invoice.xml")))
      |> String.replace(~s("Body.ttf"), inspect(@font))
      |> String.replace(~s("invoice.pdf"), inspect(output))
      |> Code.eval_string([], file: @guide)

      assert File.read!(output) =~ "<fx:ConformanceLevel>EN 16931</fx:ConformanceLevel>"
    end
  end
end
