# Width lookups and table time

Status: **implemented**, not yet released.

Two causes of slow documents that 0.5.3 left, and others that only take longer than
they should. The output does not change.

## The defects

1. **A glyph's width was found by walking a list.** `advance_widths` holds one
   width for each glyph, as a list, so finding one took steps in proportion to the
   glyph ID. In a Latin font these are low. In a CJK font they go up to tens of
   thousands, for each character measured. The export looked up the widths it
   writes in the same way, and the outline offsets (`glyph_offsets`) of each glyph
   that a subset keeps.
2. **A table was drawn cell by cell on the page itself.** Each border, text and tag
   copied all the operations already on the page, and each text and tag searched
   them for an open path. This is cause 5 of
   [the 0.5.3 design](0.5.3-layout-time.md), which left tables out.

## The changes

- **Widths, when measuring.** A font gets the widths a second time when it is
  registered, as a tuple, under `advance_widths_by_id` in its metrics.
  `advance_widths` stays a list, as its published type says. A
  `Tincture.Font.Context` made by hand from metrics without the tuple makes one for
  each measurement, and measures the same. The tuple takes one word for each
  glyph: 0.2 MB for a font of 24,411.
- **Widths and offsets, at export.** Each is needed by a few functions, once for
  each font, so they convert the list there and the document holds no more tuples.
- **Tables.** The rows are drawn with `Tincture.PDF.append_each/3`, as the lines of
  a paragraph are since 0.5.3. With a path open on the page the rows are still
  drawn on the page itself, so what was refused is refused with the same message.

## What was measured

Each change alone in a prototype, then all together, on one machine with OTP 28 and
a production build. "Allocated" is all the memory asked for during the step, "peak"
the largest heap of the process.

| Drawing | Time | of it, garbage collection | Allocated | Peak |
|---|---|---|---|---|
| 100 pages, Latin, embedded font | 2.58 → 2.41 s | 0.72 → 0.72 s | 636 → 615 MB | 19 → 19 MB |
| One page of Japanese, 24,411 glyphs | 29.6 → 8.7 ms | none | 3.0 → 2.9 MB | 20 → 20 MB |
| Table, 500 rows | 66 → 4 ms | 29 → 1 ms | 197 → 6 MB | 3 → 1 MB |
| Table, 5,000 rows | 6.8 → 0.07 s | 2.9 → 0.02 s | 19.3 → 0.06 GB | 11 → 10 MB |
| Table, 20,000 rows | 115.8 → 0.21 s | 53.7 → 0.06 s | 307 → 0.24 GB | 55 → 33 MB |
| Tagged table, 5,000 rows | 71.0 → 0.11 s | 29.8 → 0.03 s | 211 → 0.17 GB | 35 → 12 MB |

The tables have four columns, borders and `:auto` widths. The export of the page of
Japanese takes 76 ms, and took 103. The other exports take what they took.

## Default-ignorable characters

Added after the changes above, and measured from them.

`Tincture.Unicode.default_ignorable?/1` compared a character with up to 17 ranges
through `Enum.any?/2`, when a text was measured, when it was drawn and when it was
checked for missing glyphs. Two changes:

- The function has one clause with a guard for each range, made at compile time
  from the same list.
- The two places that ask it look in the font's cmap first. Both conditions have to
  hold, and the font nearly always has the character, so that settles it.

100 pages of Latin text in an embedded font, on the fast cores of one machine, the
middle one of three rounds:

| | Time | of it, garbage collection | Allocated | Peak |
|---|---|---|---|---|
| Before | 2.44 s | 0.76 s | 615 MB | 16 MB |
| Clauses alone | 1.97 s | 0.71 s | 591 MB | 16 MB |
| cmap first alone | 1.96 s | 0.70 s | 591 MB | 16 MB |
| Both | 1.97 s | 0.73 s | 591 MB | 16 MB |

Each removes nearly all of the same cost, so together they save no more than one
does. The clauses still help text whose characters the font lacks.

## Measuring text

Added after the changes above, and measured from them. Samples of the stack on those
100 pages showed where the time went:

| | Share of the time |
|---|---|
| `Unicode.combining_mark_codepoint?/1`: a regular expression for each character | 23% |
| The rest of adding up widths, in `Font.Context` | 21% |
| `Font.Context.total_pair_kerning_units/2`: a list of each pair of characters | 18% |
| `Font.font_available?/1`, asked for each word | 7% |
| `Font.Context.without_missing_default_ignorables/2` | 6% |

Every word was measured twice, when the rich text is built and when it is laid out
(`RichText.remeasure/2`, 45%), and garbage collection was 36% of the time. Three
changes, one for each of the first three costs:

- **`combining_mark_codepoint?/1`** answers `false` for a code point below U+0300
  before it gets to the regular expression. No combining mark is below it.
- **A word is measured once in a pass.** Building rich text and measuring it again
  each keep the widths they have found, by font, size and text, and drop them at the
  end. The second pass itself stays: the same font name can stand for another font in
  the document that the text is laid out in, so what one pass found is not used in
  the next.
- **`total_pair_kerning_units/2`** walks the list of characters, and makes no list of
  each pair.

100 pages of 400 words in an embedded font, on the fast cores of one machine. The
pages used so far have 12 different words, which suits the second change, so two
other texts were measured too: this repository's changelog, and words of which none
comes twice.

| | 12 words | Changelog | No word twice |
|---|---|---|---|
| Before | 1.96 s | 1.85 s | 1.73 s |
| Combining marks alone | 0.59 s | 0.57 s | |
| Widths kept alone | 0.31 s | 1.28 s | 1.45 s |
| Kerning alone | 1.82 s | 1.73 s | |
| All three | 0.27 s | 0.38 s | 0.37 s |
| of it, garbage collection | 58% | 53% | 45% |
| Allocated, before and after | 591, 193 MB | 569, 247 MB | 522, 263 MB |

The share of garbage collection is larger because the rest shrank more: in time it
fell from 0.72 to 0.16 s, 0.64 to 0.20 s and 0.66 to 0.17 s.

## What remains

`Font.font_available?/1` is still asked for each measurement, and
`Font.Context.without_missing_default_ignorables/2` still goes over each text. Both
are done less often now, and neither is changed.

## Tests

- **Growth**: `layout_growth_test.exs` has a table, a tagged table, and CJK text
  measured, laid out and exported. The CJK cases double the characters and the
  glyphs of the font together. With any one of the four old lookups or appends put
  back, a case fails, at 3.2 to 4.0 times the cost for twice the input.
- **Output**: 782 cases came out the same with the old code and the new: tables
  with several fonts, tags, borders and column specs, at several places in a
  document, and text in ten fonts with each subset option. Compared were the
  operations, the results, the structure, the exported bytes and the messages of
  the calls that are refused.
- **Default-ignorable characters**: a test compares every code point from 0 to
  0x10FFFF with a search of the ranges. A further 2,480 cases came out the same
  before and after: page text, paragraphs, fields and tables in ten fonts, with 24
  ignorable characters and 13 others, which the font has or lacks.
- **Combining marks**: a test compares every code point with how it was answered
  before, on each OTP version in CI, since the regular expression follows the Unicode
  tables of OTP.
- **Widths**: text built with one font under a name and laid out in a document where
  the name is another font has the widths of the document. 700 random texts, in two
  fonts and four sizes, with marks, ignorable characters, tabs and hyphenation, laid
  out in three ways, came out the same before and after.
