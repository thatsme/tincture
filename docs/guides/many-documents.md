# Many documents with the same fonts

Registering a font reads the whole file and parses its tables. In a document
made once that is not noticed. In a thousand invoices it is most of the work:

| 1,000 invoices of one page, with export | One after another | 16 at a time |
|---|---|---|
| The fonts registered for each invoice | 37.7 s | 6.6 s |
| One base document, with the fonts registered | 8.9 s | 1.3 s |
| The base document in `:persistent_term` | 8.3 s | 0.7 s |

Each invoice has a table of 12 rows, a paragraph and text in two embedded
fonts of about 400 KB. The files are the same, byte for byte, in all three
rows. Measured with Tincture 0.5.9 on an Intel Core i7-13700K, with Elixir
1.19.5 and OTP 28.

## A base document

A document is a value: drawing on it gives a new one and leaves the old one as
it was. So one with the fonts registered can be the start of any number of
others:

```elixir
base =
  Tincture.new()
  |> Tincture.page_size(:a4)
  |> Tincture.register_ttf_font("Body", "Body.ttf")

for number <- 1..3 do
  base
  |> Tincture.set_font("Body", 12)
  |> Tincture.text_at(56, 760, "Invoice #{number}")
  |> Tincture.save("invoice-#{number}.pdf")
end
```

The base can hold whatever the documents have in common: the page size, the
language, the PDF/A level, a letterhead. What differs, such as the title in
the metadata, is set on each one.

A font is embedded only with the characters that its own document draws. An
invoice made from a shared base holds nothing of the others.

## Across processes

A web application makes each document in a process of its own, and a value
that is sent to a process, or used in the function it is started with, is
copied to it. For a base document that is the parsed tables of its fonts,
1.5 MB for the two above, for each invoice.

What is in `:persistent_term` is read without a copy:

```elixir
defmodule Invoices do
  @key {__MODULE__, :base}

  def load do
    base =
      Tincture.new()
      |> Tincture.page_size(:a4)
      |> Tincture.register_ttf_font("Body", "Body.ttf")

    :persistent_term.put(@key, base)
  end

  def save(number, path) do
    @key
    |> :persistent_term.get()
    |> Tincture.set_font("Body", 12)
    |> Tincture.text_at(56, 760, "Invoice #{number}")
    |> Tincture.save(path)
  end
end

Invoices.load()

1..3
|> Task.async_stream(&Invoices.save(&1, "invoice-#{&1}.pdf"))
|> Stream.run()
```

**Put it there once, when the application starts.** `Invoices.load()` belongs
in `Application.start/2`, before the supervisor starts what makes the
documents. A missing or unreadable font then stops the application from
starting, rather than failing the first invoice.

Replacing or erasing a persistent term makes the VM scan every process for the
old value, and collect the garbage of those that hold it. A base document that
changes with each request or each customer does not belong there.

**The fonts stay in memory for as long as the VM runs**, also when no document
is being made. The two fonts above take 2.3 MB: 1.5 MB of parsed tables, and
the files themselves. A font with many glyphs, such as a Japanese one, takes
more.

## When it is not worth it

- **A few documents.** Registering the two fonts takes about 28 ms for each
  document, and about 50 ms for the first one after the VM starts.
- **A new font each time**, such as one that each customer uploads. There is
  nothing to share, and each one put in `:persistent_term` would stay there.
- **The standard 14 fonts.** They are not registered, so there is no file to
  read.

## Which to use

- **A few documents, or fonts chosen for each one:** register the fonts where
  the document is made.
- **A batch in one process:** a base document in a variable is enough.
- **A process for each document:** the base document in `:persistent_term`.
