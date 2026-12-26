defmodule Tincture.GuidesTest do
  @moduledoc """
  Runs the code in the guides, so a sample that stops working fails here.

  Each Elixir block is complete: it reads `Body.ttf`, and in the guide to
  electronic invoices `invoice.xml`, and writes `invoice.pdf`, or files named
  `invoice-` and a number. Only those paths are changed, to a temporary
  directory.
  """
  use ExUnit.Case, async: true

  @font "examples/fonts/LiberationSans-Regular.ttf"
  @guide "docs/guides/electronic-invoices.md"
  @external_resource @guide

  @blocks ~r/^```elixir\n(.*?)^```$/ms
          |> Regex.scan(File.read!(@guide), capture: :all_but_first)
          |> List.flatten()

  @many "docs/guides/many-documents.md"
  @external_resource @many

  @many_blocks ~r/^```elixir\n(.*?)^```$/ms
               |> Regex.scan(File.read!(@many), capture: :all_but_first)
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
    assert length(@many_blocks) == 2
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

  for {block, index} <- Enum.with_index(@many_blocks, 1) do
    test "many documents, sample #{index}, writes what a document made by itself is" do
      directory = Path.join(System.tmp_dir!(), "guide-#{System.unique_integer([:positive])}")
      File.mkdir_p!(directory)

      on_exit(fn ->
        File.rm_rf!(directory)
        :persistent_term.erase({Invoices, :base})
      end)

      unquote(block)
      |> String.replace(~s("Body.ttf"), inspect(@font))
      |> String.replace(~s("invoice-), ~s("#{String.replace(directory, "\\", "/")}/invoice-))
      |> Code.eval_string([], file: @many)

      for number <- 1..3 do
        by_itself =
          Tincture.new()
          |> Tincture.page_size(:a4)
          |> Tincture.register_ttf_font("Body", @font)
          |> Tincture.set_font("Body", 12)
          |> Tincture.text_at(56, 760, "Invoice #{number}")
          |> Tincture.export()

        assert File.read!(Path.join(directory, "invoice-#{number}.pdf")) == by_itself
      end
    end
  end
end
