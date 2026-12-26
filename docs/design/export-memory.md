# Memory and time of export

Status: step 1 to be made, step 2 an experiment.

Exporting 1,000 pages takes 13 times as long as 100 pages. The output is not to
change, and no option is added.

## What was measured

0.5.9, pages of 400 words of prose in one embedded font, on an Intel Core i7-13700K
with Windows 11, Elixir 1.19.5 and OTP 28.

| | 100 pages | 1,000 pages |
|---|---|---|
| The document before export | 6.6 MB | 59 MB |
| The file | 0.5 MB | 5.1 MB |
| Peak that export adds, whole VM | 29 MB | 214 MB |
| Export | 148 ms | 1,952 ms |
| of it, garbage collection | 63 ms | 1,007 ms |

The cause is garbage collection over the document, which stays in use throughout.
Exported from `:persistent_term`, where it is not collected, the same document takes 85
and 869 ms: in proportion to its pages.

At 1,000 pages the four walks over the operations that `Tincture.PDF.FontEmbed` makes
to find the characters, the texts, the Unicode text and the names of the fonts take
701 ms, and have the largest heap, 143 MB. Building and compressing the pages takes
1,097 ms.

## Step 1: one walk for the fonts

`FontEmbed.font_usage/1` walks the operations once and keeps, for each font, the
characters it draws, or that some are not ASCII, and its different texts. A text that
a font has already drawn is not read again. No list of the operations or of the
characters is made.

- The order of the texts does not reach the output: the codes of the characters are
  sorted, and the glyphs of a subset are a set.
- The first text that is not valid UTF-8 raises the same error as before.
- `used_char_codes_by_font/1`, `texts_by_font/1`, `unicode_text_by_font/1` and
  `font_names_from_operations/1` stay, with the same results.

## Step 2, an experiment: a process for each page

Each page's content stream is built and compressed in a process of its own, so that its
garbage is not collected together with the document. Measured with one page at a time
and with one for each core, including the copy of the page's operations, after
compression and building the text are measured apart.

It has to keep these:

- the telemetry spans of the pages arrive in page order, in the process that called
  `export/2`;
- an error reaches the caller with the same kind, reason and stack trace, and leaves no
  process and no message behind.

It is kept only if it clearly wins both in time and in peak memory.
