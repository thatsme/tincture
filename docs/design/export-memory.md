# Memory and time of export

Status: step 1 **implemented** in 0.5.10. Step 2 measured and **dropped**.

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

Measured, 0.5.9 against step 1:

| | 100 pages | 1,000 pages |
|---|---|---|
| Export | 148 → 99 ms | 1,973 → 1,259 ms |
| of it, garbage collection | 63 → 37 ms | 1,024 → 635 ms |
| Peak that export adds, whole VM | 27 → 27 MB | 208 → 107 MB |

The walk takes 38 ms at 1,000 pages. 3,000 random documents with TrueType and
OpenType fonts, fields, form XObjects and turned text came out the same, byte for
byte, and those with text that is not valid UTF-8 were refused with the same message.

### Measured again for 0.5.10

On another machine, an Intel Core i7-13700 with Windows 11, Elixir 1.19.5 and OTP 27.
The pages hold the changelog as of 0.5.8, 400 words to a page. Each export ran in a
fresh VM, straight after the document was drawn. Time and peak are from the same
export, with a second process that read the memory of the VM without pause. Each figure
is the middle one of three runs at 1,000 pages and of five at 100. The changelog gives
the time and the memory of one export for each version, the one of 1,000 pages with the
middle time of the three.

| | 100 pages | 1,000 pages |
|---|---|---|
| Export | 249 → 186 ms | 3,150 → 2,120 ms |
| Peak that export adds, whole VM | 51 → 32 MB | 258 → 160 MB |

The peak depends on when the garbage collector copies the document, so the saving is
not the same everywhere. One run of each, with OTP 27 on Windows and OTP 28 on Linux:

| Pages | Peak, OTP 27 | Peak, OTP 28 |
|---|---|---|
| 100 | in the table above | 31 → 32 MB |
| 250 | 61 → 56 MB | 78 → 69 MB |
| 500 | 102 → 77 MB | 150 → 110 MB |
| 750 | 271 → 149 MB | 216 → 159 MB |
| 1,000 | in the table above | 210 → 142 MB |
| 1,500 | 381 → 327 MB | 380 → 306 MB |

With a garbage collection forced just before the export, which `export/2` does not do,
1,000 pages of the same text on OTP 27 showed no saving: 227 and 226 MB. The time was
still shorter.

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

### What was measured

Measured on top of step 1, at 1,000 pages. Of the 1.1 s that the pages take, building
the text takes 0.67 s, compressing it 0.29 s and collecting the resources 0.1 s, each
with the garbage collection that falls in it. With the document off the heap they take
0.26, 0.26 and 0.03 s: more than half of the time to build the text is garbage
collection, and compression causes next to none.

| | Export | Peak that export adds |
|---|---|---|
| Without processes | 1,259 ms | 107 MB |
| One page at a time | 812 ms | 102 MB |
| Two at a time | 538 ms | 102 MB |
| Four at a time | 436 ms | 102 MB |
| One for each of 16 schedulers | 345 ms | 94 MB |

Starting the processes and copying the operations to them takes 75 to 91 ms of that.
At 100 pages the export takes 99, 88 and 36 ms without processes, with one and with
16, and the peak is 27 MB in all three. At 10 pages it takes 12, 12 and 8 ms, and a
single page takes the same.

### Why it was dropped

It wins in time and not in memory. The peak is reached when the garbage collector
copies the document itself, which a process for each page does not change: the document
stays where it is.

It would also have a cost of its own. An application that makes documents in parallel
already uses its cores, and an export that takes all of them slows the others; how much
was not measured. The duration in a page's telemetry span would be the time spent
waiting for the page, and not the time it took to build. The order of the spans and the
way errors reach the caller were written for the experiment, and not tested further.

The time is there to be had if a long document must be exported faster. What limits
memory is the size of the document, which only a streaming export changes
([roadmap](https://github.com/thatsme/tincture/blob/main/ROADMAP.md#8-file-size-and-streaming)).
