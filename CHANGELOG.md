# Changelog

All notable changes to this project are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.5.13] — 2026-12-28

**A paragraph with `fallback_fonts:` could run off the page, and one with `shaping:` past its
margin; both stay in their column now.** The first was so since 0.1.0 and the second since
0.2.0, in `Tincture.text_paragraph/6`: a word was measured in the font that was asked for,
whatever font drew it, and a ligature as its letters. In a standard font a Greek or Cyrillic letter has no
width, so a Greek paragraph in Helvetica with a fallback font was a single line, however long.
**Paragraphs with these options can break into other lines, and a document can need more
pages.** Documents without them are written as before, byte for byte
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.13-fallback-and-ligature-widths.md)).

<a id="upgrading-from-0512"></a>

### Upgrading from 0.5.12

- **Without `fallback_fonts:` and `shaping:`** nothing changes.
- **With `fallback_fonts:`** a paragraph with characters from a fallback font breaks into
  lines by the widths of the fonts that draw it. One that ran off the page gets the lines it
  needs, and what follows it may need more room.
- **With `shaping:`** a paragraph in a font that has ligatures can break elsewhere, and its
  right-aligned, centred and justified lines move to where they belong.
- **Code** needs no change: no function, option or type is different.

### Fixed

- **The width of a word is the width that is drawn** with `fallback_fonts:`, with `shaping:`
  (`:latin_ligatures` or `:gsub_ligatures`) and with both, in `Tincture.text_paragraph/6`: left-
  and right-aligned, centred, justified, rotated, hyphenated and with `bidi: :basic`.

### Changed

- **Paragraphs with `shaping:` take about a quarter of the time**, 8 ms a page where it was 35:
  the ligatures of a font are looked up once for a paragraph, not for every word.

### Known defect

- **With `bidi: :basic` and `kerning: :gpos`**, a right-to-left word that contains Latin letters
  can miss the margin, by 1.1 points at size 10 in the word tried. 0.5.12 does the same.

### Testing

- `test/tincture/measured_width_test.exs` covers fallback fonts, ligatures and both, and long
  Greek and Cyrillic paragraphs in Helvetica.
- `scripts/measured_width_check.py`, run by CI, asks PDFium and pdf.js where the lines of such
  paragraphs end, and has to catch every wrong line in files laid out as through 0.5.12.

## [0.5.12] — 2026-12-28

**Text is as wide on the page as it was measured, so it stays inside its margin.** Text was
measured with kerning and drawn without it: right-aligned text, among it amounts with "11" in
many embedded fonts, ran up to a few points past its margin, and so did justified lines.
**Lines can break differently now, and a document that just fits its page can need one more.**
`Tincture.Font.Context.text_width/5` gives other widths by default, without kerning
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.12-measured-width.md)).

<a id="upgrading-from-0511"></a>

### Upgrading from 0.5.11

- **Text in a font with kerning moves.** In left-aligned text too: the words after a word
  with kerning stand further right, since the space after that word has its full width
  again. It was narrower by the kerning that had been measured in the word and not drawn.
- **Lines that were wider than their column** break earlier, so a paragraph can get a line
  more, and a document a page.
- **Right-aligned and centred text** starts further left, and `:auto` columns, the areas of
  links and the bounding boxes of figures get wider. In Courier nothing changes.
- **`Tincture.Font.Context.text_width/5` and `measure/4`** leave out kerning for a context
  from `from_pdf/1`. Code that measures text and then draws it needs no change: the width is
  now the one that is drawn.
- **Code that measures text by hand and draws it with `kerning: :gpos`** builds the context
  with `Tincture.Font.Context.from_pdf(pdf, kerning: :gpos)`.

### Added

- **`Tincture.Font.Context.from_pdf/2`**, with the option `:kerning`: `:off`, the default, or
  `:gpos`, for the width of text that is drawn with `kerning: :gpos`.

### Fixed

- **The measured width is the drawn width** in the standard fonts, in fonts from `:afm_path`
  and in embedded fonts: in paragraphs, `Layout.Box`, `Layout.Template`, `Layout.Table`, form
  fields, links, figures, and for the text that follows a piece in a fallback font. In
  Liberation Sans at size 10, "1.111,11" was measured 2.2 points too narrow, and "AVATAR" in
  Helvetica 3.9.
- **`kerning: :gpos` in `Tincture.text_paragraph/6`** no longer measures kerning in text in a
  standard font, where none is drawn, and draws the kerning between an added hyphen and the
  letter before it in tagged text.

### Known defect

- **In `Tincture.text_paragraph/6`, text with `fallback_fonts:` or `shaping:`** can still be
  wider or narrower than it was measured, by up to 8.6 points at size 10 in the texts tried.
  See the [README of 0.5.12](https://github.com/thatsme/tincture/blob/v0.5.12/README.md#known-defect).
  A fix is planned for 0.5.13.

### Testing

- `test/tincture/measured_width_test.exs` lays text out against a right margin in every way
  the library offers, and adds up where it ends from the widths in the font files.
- `scripts/measured_width_check.py`, run by CI, asks PDFium and pdf.js the same about finished
  files, and has to catch the defect in files that are written with it.

## [0.5.11] — 2026-12-28

**Text in the standard fonts is right with "ä", "€" and quotation marks.** Since 0.1.0,
page text in Helvetica, Times or Courier was drawn wrong as soon as it had a character
outside ASCII: "Geräte" appeared as "þÿG e r ä t e". Documents whose text in these fonts is
all ASCII, or that use embedded fonts only, are written as before, byte for byte
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.11-standard-font-text.md)).

### Fixed

- **Page text in a standard font** is written in WinAnsi, the encoding form fields already
  use, and the font says so. This holds for every function that draws text. In a document
  where a font draws such a character, its `'` and `` ` `` are straight on every page; in an
  all-ASCII document they stay curly, as before.
- **€ – — ‘ ’ “ ” … •**, the other WinAnsi characters above U+00FF and the no-break space
  have their real widths. They were measured as zero, so what followed was drawn over them,
  and a right-aligned form field with "€" stood too far to the right. Lines with these
  characters can break elsewhere now.
- **A soft hyphen, a zero-width space** and other characters with no glyph of their own are
  left out of text in a standard font, and have no width.

### Changed

- **A character a standard font cannot draw raises `ArgumentError`**, as in an embedded font
  and in form fields, naming the character, the font and the solution. It was drawn as other
  characters. In Symbol, in ZapfDingbats and in a font from `:afm_path` this holds for every
  character outside ASCII; ASCII is drawn as before.
  *Migration:* register a TrueType or OpenType font that has the character, and draw the text
  with it.

### Testing

- `scripts/standard_font_check.py`, run by CI, draws every character of the 14 fonts in
  PDFium and pdf.js and compares it with the glyph of that name, at the place that Adobe's
  widths give it.

## [0.5.10] — 2026-12-28

**Long documents export a third faster.** Exporting 1,000 pages takes 2.12 s instead of
3.15 s. The peak memory is usually lower too, by an amount that depends on the document
and the OTP version: in our measurement, 160 MB instead of 258 MB. There is nothing to
change when upgrading from 0.5.9: no function, option or result changes, and the exported
files were the same, byte for byte
([design](https://github.com/thatsme/tincture/blob/main/docs/design/export-memory.md)).

### Fixed

- **`export/2` and `save/3`** find the characters of the embedded fonts in one pass over
  the document instead of four, and read a repeated text once.

## [0.5.9] — 2026-12-26

**Faster, with the same output.** Large tables and text in an embedded font are drawn in
a fraction of the time. No function, option or result changes, and every document that
was compared came out as in 0.5.8, byte for byte
([design](https://github.com/thatsme/tincture/blob/main/docs/design/lookup-and-table-time.md)).

| Drawing, without export | 0.5.8 | 0.5.9 |
|---|---|---|
| 100 pages of prose in an embedded font | 2.41 s | 0.38 s |
| A table of 5,000 rows | 6.0 s | 0.05 s |
| A table of 20,000 rows | 113 s | 0.21 s |
| A tagged table of 5,000 rows | 70 s | 0.11 s |
| A page of Japanese, in a font of 24,411 glyphs | 32 ms | 9 ms |

With export, the 100 pages take 0.50 s and took 2.56 s. All were measured on one
machine, an Intel Core i7-13700K with Windows 11, Elixir 1.19.5 and OTP 28. The prose is
this changelog as of 0.5.8, 400 words to a page. The tables have four columns.

### Fixed

- **`Layout.Table.render/6`** takes time that grows with its rows. Twice the rows took
  four times as long.
- **Text in an embedded font** is measured faster: a word that comes again in a text is
  measured once, and most characters are no longer tested with a regular expression.
- **Text in a font with many glyphs**, such as a Japanese one, is measured in time that
  does not depend on where in the font its glyphs are.

### Documented

- **[Many documents with the same fonts](https://github.com/thatsme/tincture/blob/main/docs/guides/many-documents.md)**,
  a new guide: 1,000 invoices of one page, 16 at a time and with export, take 0.7 s from
  one base document in `:persistent_term`, and 6.6 s when each registers its two fonts.

## [0.5.8] — 2026-12-24

**Ten corrections in text boxes, page templates and tables.** Text stands inside its
box, goes on from box to box as the same paragraphs, and is tagged as such. Pages have
the size that their template is made for. The faults and what was measured are in the
[design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.8-boxes-templates-tables.md).

<a id="upgrading-from-057"></a>

### Upgrading from 0.5.7

- **Text in a box moves down**, by 0.8 of the size of its first line: 8.8 points at size
  11. The `y` of a box is its top edge, as documented, and was used as the first
  baseline. The lines and pages of text in one size and one width stay as they were. A
  program that lowered `y` to make up for this can stop. `Tincture.text_paragraph/6`
  still has its first baseline at `y`.
- **A `Layout.Template` without a `:page_size` takes the size of the document**, A4 by
  default, and not Letter. Its `page_size` is `nil` and its `body_boxes` are empty until
  it draws. `page_size: :letter` gives the old layout, now on Letter pages.
- **A template with a `:page_size` sets it** for the pages it draws on. They had the
  size of the document.
- **`spill_text` of a box, a page or a document** has line breaks only where the text
  has them. It had one at the end of every line.
- **Without `:line_height`, text of several sizes** has other distances between its
  lines, also in `Tincture.text_paragraph/6`, and a box can hold more of them.
- **In a tagged document**, text in a box is one `/P` for each paragraph, and not one
  for each box.

### Fixed

- **`Layout.Box`** draws its first line inside the box.
- **Text that goes on in a box of another width** is broken into lines for that width.
  It kept the lines of the box before, each broken once more.
- **A justified line that ends in a line break** is not stretched, in boxes and in
  `Tincture.text_paragraph/6`.
- **Lines of different sizes** do not run into each other: a line has the height that
  its own size asks for, and not that of the line above it.
- **`Layout.Template`** makes its pages the size that it lays them out for.
- **`Layout.Template.render_document/4`** keeps the fonts, sizes and styles of the text
  after the first page. It drew all of it in the style of the first run.
- **`render_document/4` stops** after a page whose body is too low for a line. It added
  empty pages up to `:max_pages`.
- **`Layout.Template.with_footer/3`** reserves at least 1.8 times the size of the footer,
  so that a large one does not reach into the body, unless `:height` is given.
- **A paragraph in a tagged document** is one `/P`, also where it runs over several
  boxes or pages. With another `:tag_as`, the text is one element as a whole. A box
  without lines gets no element.
- **An empty cell in a tagged table** has its `/TD` or `/TH`. Without it the document
  failed PDF/UA-1, clause 7.2, and was exported without a warning.
- **An `:auto` column** is wide enough for a header in `:header_font`.

### Documented

- Line breaks that follow each other count as one, so that an empty line between two
  paragraphs is not drawn. The cells of a table do not wrap, and a table does not
  continue on the next page.

## [0.5.7] — 2026-12-24

**A rotated paragraph is turned as a whole.** With `:rotate`, each word was turned
where it stood, so that at 90 degrees the words lay over each other.

<a id="upgrading-from-056"></a>

### Upgrading from 0.5.6

Text with `:rotate` at any angle but 0 is drawn in other places: turned about the `x`
and `y` of the call, anticlockwise. A program that placed rotated words one by one to
get round the defect, each with a call of its own, is not affected. Text that is not
rotated comes out as it did, to the byte.

### Fixed

- **`:rotate`** in `Tincture.text_paragraph/6`, `Layout.Box` and `Layout.Template`
  turns the lines as well as the words in them. A paragraph is turned about the point
  where its first baseline begins, and each box about its own `x` and `y`
  ([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.7-rotated-paragraphs.md)).
- **`Tincture.text_at_rotated_with_fallback/5,6,7`** draws its pieces along the turned
  baseline, when a text needs a second font and with `kerning: :gpos`.

## [0.5.6] — 2026-12-24

**Paragraphs can be hyphenated**, with `hyphenate: :en_gb`, and **justified text
with `line_break: :optimal` has more even spaces**: by default it was broken where
`:greedy` breaks it.

<a id="upgrading-from-055"></a>

### Upgrading from 0.5.5

Justified text with `line_break: :optimal` breaks at other places, unless it has a
`:justify_max_space_multiplier` and the default cost model. A paragraph can have a
line more or less, and pages can end elsewhere. All other text comes out as it
did, and nothing is hyphenated unless it is asked for.

A `:widow_penalty` or another penalty in such text used to win whatever it did to
the spaces, since lines cost nothing. It is now weighed against them: 150 accepts
spaces up to about three and a half times their natural width. A larger number
accepts wider ones.

### Added

- **`:hyphenate`**, for `Tincture.text_paragraph/6`,
  `Typography.layout_paragraph/3`, `Layout.Box` and `Layout.Template`, divides
  words at the ends of lines by the patterns of a language: `:en_gb`, `:da_dk`,
  `:fi_fi`, `:nb_no` or `:sv_se`. `:hyphen_left_min` and `:hyphen_right_min` are the
  fewest letters before and after a division, 2 and 3 by default
  ([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.6-hyphenated-paragraphs.md)).
  - Words with a digit, web and e-mail addresses, and paths stay whole. A word
    wider than its line is divided where the language allows it, and otherwise
    runs over the edge as before.
  - In a tagged document an added hyphen is marked as a soft one, U+00AD, as ISO
    32000-1 (14.8.2.2.3) asks. No veraPDF rule checks it, so
    `scripts/soft_hyphen_check.py` does in CI.
  - `spill_text` has divided words whole again.
  - With `:optimal`, `:hyphen_penalty` and `:consecutive_hyphen_penalty` have
    defaults above 0 in hyphenated text.
  - In Swedish and Norwegian, some compounds that take back a dropped consonant
    when they are divided are divided without it: "nat-tåg" for "natt-tåg".
- `:context` for `Typography.layout_paragraph/3` and
  `layout_paragraph_with_spill/4`, to measure the parts of words in an embedded
  font. The functions that draw do not need it.
- `Typography.RichText.Word` has a `part`, which is `nil` but in divided words.
- `examples/hyphenated.exs`.

### Fixed

- **Justified text with `line_break: :optimal` is compared by how far its spaces
  stretch.** With the default `justify_max_space_multiplier: :infinity` every line
  cost nothing, and so did most with `optimal_cost_model: :quadratic`. In 150
  paragraphs 220 pt wide, one line in 20 had spaces of 4.1 times their natural
  width or more, and now it is 3.6 times; for one in 100 it is 6.2 instead of 8.6
  ([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.6-optimal-justified.md)).

## [0.5.5] — 2026-12-24

**A line no longer ends inside a word that changes style.** Text such as
"see the **contract**, which" could be broken before the comma, and a word with
a part in italics in the middle.

<a id="upgrading-from-054"></a>

### Upgrading from 0.5.4

Lines can end in other places, and so can boxes and pages, in rich text where the
style changes inside a word or between a word and its punctuation. Text in one
style, and text whose style changes only at spaces, comes out as it did.

### Fixed

- **A word in several styles is one word** in `Tincture.text_paragraph/6`,
  `Typography.layout_paragraph/3`, `Layout.Box` and `Layout.Template`, with
  `line_break: :greedy` and `:optimal`. Of 160 generated paragraphs with bold
  words before commas, 29 had a line that started with a comma. A word wider
  than its line is still broken where the style changes, so that no text runs
  over the edge that did not before
  ([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.5-words-of-two-styles.md)).
- `:widow_penalty` and `:orphan_penalty` count such a word as one.

## [0.5.4] — 2026-12-23

**Hyphenation breaks words in the right places.** `Typography.Hyphen.hyphenate/3`
gave wrong breaks in all five languages: 31 of 78 everyday words. No document
that Tincture lays out itself changes, because paragraphs, boxes, tables and
templates do not hyphenate. This matters to code that calls `Hyphen.hyphenate/3`
or `LineBreak.break_text/5` itself.

<a id="upgrading-from-053"></a>

### Upgrading from 0.5.3

- **`Hyphen.hyphenate/3` returns other parts for many words**, in English too:
  "hyphenation" is `["hy", "phen", "a", "tion"]`, and was `["hy", "phena", "tion"]`.
  A test that compares the parts needs new expected values.
- **Words with accented letters are hyphenated** on every version of Erlang/OTP.
  On OTP 28 they were left whole.
- `:left_min` and `:right_min` count letters, and were bytes. A word of four
  letters or fewer is left whole; it was four bytes. A value of 1 is honoured,
  where a single letter was always kept with its neighbour.
- **`LineBreak.break_text/5` returns other lines** where it breaks a word, by the
  same rules, and can end a line after a hyphen that is in the word itself.
- An unsupported locale raises an `ArgumentError` that names it, and was a
  `FunctionClauseError`.

### Fixed

| | Through 0.5.3 | Now |
|---|---|---|
| a word that several patterns match | di-f-fer-ent | dif-fer-ent |
| a word with å, ä, ö, æ or ø | kärl-ek | kär-lek |
| a word with a hyphen of its own | "well-known" lost it | keeps it |
| a word in the list of exceptions, written with a capital | "However" became "how-ever" | How-ever |
| `LineBreak.break_text/5` | hyphens inside a line, as in "er-able" | only where a line ends |

CI now compares the breaks of 41,000 words with those of pyphen, an independent
library. Every hyphenation pattern is used in at least one of them, except those
for whole words of four letters or fewer, which are never broken
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.4-hyphenation.md)).

- **Option types that Dialyzer read as wrong.** The published types now have
  every documented option: `:tag` and `:tag_as` in `Layout.Box` and
  `Layout.Template`, `:tag` in `Layout.Table`, `:page_number` and `:page_total` in
  `Layout.Template.render/4`, and `:infinity` for `:justify_max_space_multiplier`.
- **The documentation says that paragraphs are not hyphenated.** The README and
  the module documentation read as if they were.

## [0.5.3] — 2026-12-23

**Long text is laid out in time that grows with its length.** Until now, twice
the text could take four times as long or more. Nothing else changes: no
function, option or result, and every document comes out as it did in 0.5.2.

### Fixed

- **`Layout.Template.render_document/4`** laid out all the remaining text again
  on every page. A document of 8,000 words in Times-Roman takes 0.3 s; 0.5.2
  had not finished it after 20 s.
- **`line_break: :optimal`** takes 0.2 s for a paragraph of 2,000 words instead
  of 8 s.
- **Building a document page by page** no longer slows down as the document
  grows. 1,000 pages of 945 words in an embedded font take 69 s; a similar
  document took 337 s in 0.4.0.
- `RichText`, `Typography.layout_paragraph/3`, `Tincture.text_paragraph/6`,
  `Layout.Box` and `LineBreak.break_text/5` are faster on long text for the same
  reasons ([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.3-layout-time.md)).

### Known limits

- The result of `render_document/4` holds, for every page, all the text after
  it, so its memory still grows with the square of the page count. For many
  hundreds of pages, build page by page with `render/4`.
- `Layout.Table.render/6` still takes more than twice as long for twice the
  rows, when one call draws very many.
- A word with a letter outside ASCII, such as "é" or "ø", is hyphenated on
  Erlang/OTP 26 and 27 but not on OTP 28, so `LineBreak.break_text/5` can break
  the same text differently. OTP 28 gives what the documentation of
  `Hyphen.hyphenate/3` says: such words are left whole. There, one too long for
  its line is cut without a hyphen. Earlier versions do the same.
- The published types leave out two documented options, `:tag` in
  `Layout.Box` and `Layout.Template`, and `:infinity` for
  `:justify_max_space_multiplier` in `Typography`. Both work, but Dialyzer
  reports a call that passes them.

## [0.5.2] — 2026-12-23

**Characters missing from a TrueType subset, variants, and field text cut
off.** Some characters were drawn blank, and a form field's text could sit too
low in its box. The text itself was right, so searching or copying from a file
did not show it.

<a id="upgrading-from-051"></a>

### Upgrading from 0.5.1

- **Text in a form field with an embedded font moves**, usually up, and an
  automatic size changes: the field now uses the font's line height instead of
  its bounding box. Arial in a 22-point field goes from 14.1 to 16.4 points,
  where Adobe Acrobat Reader gives Helvetica 16.3. The lines of a multiline
  field and the rows of a list are spaced by the line height too. To keep a
  size, pass `:size`. This applies to text and choice fields and to a
  signature's label. Fields in a standard font such as Helvetica do not change.
- **Text with a variation selector changes**, and so does text above U+007E in
  a TrueType font registered with `subset: :ascii_basic`. A test that compares
  the bytes of such a document needs a new expected value. All other documents
  are byte-identical.
- **The limit of 2,048 characters above U+FFFF in one font** now also counts
  each different pair of a character and a variation selector it draws. Text
  over the limit raises `ArgumentError`; register the font under a second name,
  and draw part of the text with that.

### Fixed

| What was wrong | Since | What a reader saw |
|---|---|---|
| a character above U+007E in a TrueType font with `subset: :ascii_basic` | 0.1.0 | a blank |
| a character with a variation selector that has its own glyph, in a TrueType font | 0.1.0 | a blank, also where the character stands without the selector; with `subset: :none`, the variant in both places |
| the same in an `.otf` font | 0.1.0 | a blank through 0.5.0, and in 0.5.1 the usual glyph instead of the variant |
| a variation selector that asks for the usual glyph, in a TrueType font | 0.1.0 | a gap after the character |
| text in a form field, in a font with a tall bounding box | 0.4.0 | text too low; in Noto Sans JP, cut off |

A character and its variation selector are now drawn as one glyph, and copied
text keeps both. One document can hold several variants of a character
([design](https://github.com/thatsme/tincture/blob/main/docs/design/0.5.2-subsets-and-field-lines.md)).

### Added

- 22 more documents in `scripts/glyph_check.py`, for the above. On 0.5.1, 83
  of its 115 checks pass.

## [0.5.1] — 2026-12-22

**The right glyphs in embedded fonts.** Text in an OpenType (`.otf`) font could
be drawn as blanks or wrong characters, and so could rare characters in a
TrueType font. Form fields in such fonts had the same faults. Copied text was
right, so searching or copying from a file did not show it.

<a id="upgrading-from-050"></a>

### Upgrading from 0.5.0

- **A variable (CFF2) `.otf` font is now refused** when it is registered. PDF
  cannot embed one (ISO 32000-1, Table 126). Register a static `.otf` or `.ttf`
  font of the same family. Files made with such a font looked right in Chrome
  if their text was plain ASCII; Firefox drew nothing.
- **Every document with an `.otf` font changes**, so a test that compares its
  bytes needs a new expected value. All other documents are byte-identical,
  unless they draw a character above U+FFFF, or have an editable field in a
  TrueType font that contains one.
- **A font that cannot be drawn correctly now raises `ArgumentError`**, where a
  wrong file was written before:

| Raised when | What to do |
|---|---|
| an `.otf` has no `CFF ` table | register a static `.otf` or `.ttf` font of the same family |
| an `.otf`'s CFF table is damaged | use an undamaged copy, or the font's `.ttf` version |
| an accented glyph is built from parts that are missing or cannot be followed | use a newer version of the font, or its `.ttf` version |
| an `.otf`'s `FontMatrix` contradicts its units per em | use another version of the font |
| one font draws more than 2,048 different characters above U+FFFF | register the font under a second name, and draw part of the text with it |
| an `.otf` forbids subsetting and has too many glyphs to embed whole | use a font with fewer glyphs, such as one for a single region |

The first is raised at registration, the others at export.

### Fixed

| What was wrong | Since | What a reader saw |
|---|---|---|
| any character above U+007F in an `.otf` font | 0.1.0 | blanks or wrong characters, in all text of that font |
| ASCII text in a CID-keyed `.otf` font, such as Noto Sans CJK | 0.1.0 | in Firefox, a box for every character |
| two characters above U+FFFF that share their first UTF-16 unit, such as U+20BB7 and U+20B9F, in a TrueType font | 0.1.0 | blanks or wrong characters, in all text of that font |
| any other character above U+FFFF in a TrueType font | 0.1.0 | the character was right, with a box or a gap over the next one |
| a character with two variation selectors that have different glyphs, in a TrueType font | 0.1.0 | wrong characters, in all text of that font |
| a form field in an `.otf` font, plain ASCII included | 0.4.0 | blanks or wrong characters, in the field and in page text in the same font |
| an editable field in a TrueType font that contains two characters that clash as above, plain ASCII included | 0.4.0 | the same |

- An `.otf` font is embedded as a CID-keyed CFF font. In the documents
  measured, with a Latin and a Japanese font, the file is 48–69% smaller with
  the default subset, and 4–40% with `subset: :none`.
- A CFF real number without a digit before the point, such as `.0375`, was
  refused, and the font's CFF metadata with it.

**A limit in editable fields:** one font can hold 2,048 characters above
U+FFFF. In a font with more, those the document draws come first and then the
lowest-numbered; a viewer cannot type the rest in that font. `text_field/7`
says so, and what Adobe Acrobat Reader does with typed text.

### Added

- `scripts/glyph_check.py`, run by CI: 38 documents in real `.otf` and `.ttf`
  fonts, with text on the page, in form fields, and typed into them by each
  engine. Each character is compared in PDFium and pdf.js with the same
  character drawn by FreeType. On 0.5.0, 10 of its 73 checks pass.

## [0.5.0] — 2026-12-22

**Electronic invoices.** Tincture writes Factur-X files, called ZUGFeRD in
Germany: one PDF holding the page a person reads and the XML that accounting
software reads. CI validates the example with veraPDF and with Mustang, an
open-source validator for the format. The
[guide](https://github.com/thatsme/tincture/blob/main/docs/guides/electronic-invoices.md)
covers the whole path.

**Every stream is now Flate-compressed, except the XMP metadata.** Page
content, form XObjects and form-field appearances, embedded font programs,
ToUnicode maps and the ICC output profile were written uncompressed; the
XMP stays readable to tools that do not parse PDF (ISO 32000-1 14.3.2).

- **Size:** the sixteen committed example files total 2,124,584 bytes,
  45% of the 4,747,442 they take uncompressed, from 39% to 53% each. A
  1,000-page document of text in two embedded fonts goes from 47.5 MB to
  9.5 MB.
- **Cost**, measured on that document, three runs each on one machine:
  - exporting it takes 5–10% longer (48.3–49.8 s against 43.8–47.2 s), with
    no measurable difference at 100 pages;
  - the memory export adds to the VM is unchanged, about 0.9 GB at 1,000
    pages. ROADMAP section 9 gives the method.

`compress: false` on `export/2` and `save/3` writes the bytes 0.4.2 wrote,
except in a tagged document whose `Layout.Template` draws a header or a
footer, which is now marked as one (see Fixed).
`export/2` and `save/3` now raise on an option they do not know, as 0.4.1's
warning announced. [Upgrading from 0.4.x](#upgrading-from-04x) says what a
test suite will see, and what to do.

### Breaking

- **`export/2` and `save/3` raise `ArgumentError` on an option they do not
  know.**
  - 0.4.1 warned (W10), naming the key and announcing this raise: "Unknown
    options are ignored now; this will raise in 0.5.0." Before 0.4.1 such a
    key was ignored without a word, so a misspelt `enforce` exported the
    document as if nothing had been passed.
  - The message names every unknown key and the known ones, `:enforce` and
    `:compress`.
  - The refusal comes before anything is exported: `save/3` creates neither
    the file nor its directory.
  - *Migration:* correct or remove the key.
- **Every document's bytes change.** The content of almost every stream is
  now Flate data, so `/Length` and every object offset after it move. Code
  that compares output byte for byte, hashes it, or reads content streams,
  appearance streams or font programs out of the file as text sees
  different bytes. *Migration:* inflate the streams before reading them,
  locating each stream's data by its `/Length` (compressed data can contain
  any byte, including the bytes of `endstream`), or export with
  `compress: false`, which writes 0.4.2's bytes, but for the header and
  footer mark under Fixed.

### Added

- **File attachments: `attach_file/4`.** Embeds a file in the document, which a
  reader lists, opens and saves.
  - `:mime_type` and `:relationship` are required, and `:description` and
    `:modified` optional. An unknown option raises `ArgumentError`.
  - The file is reachable both from the catalog's name tree and as an
    associated file, which PDF/A-3 requires.
  - At PDF/A-2, `export/2` refuses an attachment (`:attached_file`, ISO 19005-2
    clause 6.8): part 2 allows only files that are themselves PDF/A.
- **Electronic invoices: `attach_facturx/3`.** Attaches invoice XML as
  Factur-X 1.10 (ZUGFeRD 2.6) requires, and writes the metadata that announces
  it.
  - The profile, MINIMUM to EXTENDED or XRECHNUNG 3.0, is read from the XML's
    guideline identifier. An unknown one raises.
  - A French extended invoice goes in a PDF as EXTENDED, as XP Z12-012
    version 1.5 (Annex A) requires. Its EXTENDED-CTC-FR identifier is for an
    XML file sent on its own; the error for it names the one to use.
  - `:modified` is required. `:relationship` defaults to `:alternative`, which
    France and Germany both allow.
  - `export/2` refuses the document unless it is PDF/A-3.
  - Tincture does not produce or validate the XML, and cannot see whether it
    agrees with the page.
- **`facturx.exs`**, an accessible electronic invoice at PDF/A-3a and PDF/UA-1.
  CI validates it with veraPDF and with Mustang 2.27.0.
- **An invoice in every profile, validated in CI.** Mustang checks MINIMUM to
  EXTENDED and XRechnung 3.0, with warnings as failures. A further check finds
  what Mustang and veraPDF both accept: metadata that names another profile,
  the wrong relationship, and a page that disagrees with the XML.
- **qpdf reads every example PDF in CI**, those that claim no standard too.
- **Text contrast is checked in CI** on every PDF/UA example, against WCAG 2's
  4.5:1 and 3:1, form fields included. veraPDF does not check it.
- **Every testable way to fail PDF/UA-1 is tried in CI.** For each of the 134
  such conditions of the Matterhorn Protocol 1.1, a PDF with that fault has to
  be noticed: by veraPDF, by a check of the project's own, or by the record of
  how each example reads. The README gives the numbers, and names the 18
  veraPDF rules that have nothing to check in the examples.
- **`attached_files.exs`**, the first example at PDF/A-3. CI validates it at 3b
  and 3u, and reads the attached files back with pikepdf and PDFium.
- **Two documents:** a guide to electronic invoices, whose code the tests run,
  and an architecture document.
- **`artifact/3`** takes `type:`, one of `:header`, `:footer`, `:watermark`,
  `:pagination`, `:layout`, `:page` and `:background`. `artifact/2` writes
  what it wrote before.
- **`compress:` on `export/2` and `save/3`**, `true` by default. `false`
  writes every stream uncompressed, as 0.4.2 did. Any
  value but `true` or `false` raises `ArgumentError`.
- **Images in a validated example.** `archival.exs` places a PNG with
  transparency, written with a soft mask, and a baseline JPEG, each a
  `Figure` with alternative text. They are the corpus's first images, so
  PDF/A-2's image dictionary rules, ISO 19005-2 clause 6.2.8 tests 1–4, now
  have something to check. Both images were generated with FFmpeg; the
  commands are in `examples/images/README.md`.

### Changed

- **Telemetry sizes are compressed sizes.** The page span's `:byte_size` is
  the content stream's length as written, so compressed by default, and the
  font embed span's `:byte_size` is the compressed bytes the font
  contributed. With `compress: false` both are the uncompressed sizes, as
  before.

### Deprecated

- **An unknown option to any other public function that takes keyword
  options warns (W11)**, and will raise in 0.6.0.
  - The warning goes through `IO.warn/1`, once per call. It names the
    function, every unknown key and the keys the function reads.
  - Before 0.5.0 such a key was ignored without a word.
  - A function that passes its options on to another public function passes
    on only that function's keys, so a call warns once, under the name of
    the function called.
  - `place_form_xobject/5` already raised on an unknown key, and still does.

  The 35 functions, by family:

  - **Form fields:** `text_field/7`, `checkbox/6`, `radio_group/4` (its
    options and each button's), `push_button/7`, `signature_field/7`,
    `choice_field/7`. *Migration:* use the key the field reads. `checked:
    true` on `checkbox/6` is `value: true`; it was ignored, so such a box was
    left unchecked.
  - **Links, structure, signing and encryption:** `link/7`, `text_link/6`,
    `tag/4`, `sign/3`, `encrypt/2`, `PDF.Encrypt.new/1`. *Migration:*
    correct or remove the key the warning names.
  - **Fonts and text drawing:** `register_ttf_font/4`,
    `register_otf_font/4`, `text_at_with_fallback/6`. *Migration:* correct
    or remove the key.
  - **Graphics:** `set_alpha/2`, `linear_gradient/7`, `radial_gradient/7`.
    *Migration:* correct or remove the key.
  - **Paragraphs and layout:** `text_paragraph/6`, `Layout.Box.flow_text/7`
    and `flow_across_boxes/4`, `Layout.Table.render/6`, and
    `Layout.Template`'s `new/1`, `with_header/3`, `with_footer/3`,
    `render/4`, `render_document/4` and `render_xml_document/3`.
    *Migration:* correct or remove the key. `:fallback_fonts`, `:bidi`,
    `:shaping` and `:kerning` were never read by the `Layout.Box` and
    `Layout.Template` functions, only by `text_paragraph/6`, so they now
    warn there. `render_document/4` sets each page's number itself and
    never read `:page_number`; `:page_number_start` is the key it reads.
  - **Typography:** `Typography.layout_paragraph/3` and
    `layout_paragraph_with_spill/4`, `Typography.LineBreak.break_text/5`,
    `Typography.Hyphen.hyphenate/3`, `Typography.RichText.from_plain/2` and
    `from_runs/2`, `Font.Context.text_width/5`. *Migration:* correct or
    remove the key.

### Fixed

- **The refusal of an untagged document at PDF/A level A names the right
  clause**, 6.7.3.3, in the message `export/2` raises and in
  `Tincture.PDF.Archival.violations/1`. It said 6.8, which is not about
  tagging. What is refused has not changed.
- **A running header and footer say what they are.** ISO 14289-1 clause 7.8
  asks for them to be marked as pagination artifacts, and as a header or a
  footer.
  - `Layout.Template` marked them as artifacts and no more, in every tagged
    document, 0.4.2's included. A reader skipped them already; now the file
    also says why. Nothing has to change in the calling code.
  - veraPDF has no rule for this and PAC did not report it. The Matterhorn
    Protocol lists it (18-001 and 18-002) among what a person has to judge.
  - A document that draws its own header passes
    `type: :header` to the new `artifact/3`.
- **`accessible.exs` tagged the labels under its chart as a `Caption`.** They
  are part of the chart, and now of its `Figure`.
- **Diagrams on HexDocs** are drawn when a page is reached from another one,
  not only when it is opened directly. Seven links to headings, which worked on
  GitHub and not on HexDocs, work on both.

<a id="upgrading-from-04x"></a>

### Upgrading from 0.4.x

Running 0.4.1's own test suite against 0.5.0 shows what changes. A test
that reads the output's bytes sees compressed data, and a test that relied
on an unknown option being ignored sees a raise or a warning. Each kind,
with what it sees and what to do:

| What the test does | What it sees in 0.5.0 | Why | What to do |
|---|---|---|---|
| Matches the exported file with a regex, `=~` or `String.contains?`, looking for content operators, field appearances or font names inside streams | no match | the streams are Flate data | inflate the streams first, or export with `compress: false` |
| Slices a stream out of the file by searching for `stream` and `endstream` | compressed bytes, or a stream cut short | the data is Flate, and Flate data can contain the bytes of `endstream` | find the data by `/Length`, then inflate it |
| Checks a document's content streams with a parser of its own, including on committed files read from disk | Flate data where operators were | the same | inflate first, or check files built with `compress: false` |
| Extracts an embedded font program (`FontFile2` or `FontFile3`) | Flate data | the program is compressed; `/Length1` stays the program's decoded size | inflate, and compare the result with `/Length1` |
| Pins the output's hash or size | a different hash and a smaller size | every document's bytes change | pin again, or pin output built with `compress: false`, which is 0.4.2's |
| Decrypts the streams of an encrypted document and reads them | Flate data after decryption | streams are compressed and then encrypted, the order ISO 32000-1 7.6.2 gives | decrypt, then inflate |
| Calls `export/2` or `save/3` with an unknown option and expects the 0.4.1 warning, or expects the output unchanged | `ArgumentError` | 0.4.1's warning (W10) announced the raise | correct or remove the key, and assert the raise if the test is about it |
| Calls any of the 35 functions under Deprecated with an unknown option (not from 0.4.1's suite; see below) | a warning on standard error | W11; it will raise in 0.6.0 | correct or remove the key |

Every row but the last comes from running 0.4.1's suite against 0.5.0. The
last does not: that suite passes no unknown option to the 35 functions, so it
never sees the warning. It is listed because code with a misspelt key does.

## [0.4.2] — 2026-12-03

**In Acrobat Reader, text in some embedded fonts could not be copied,
searched or read aloud, and form field values were not extracted.** This
affected:

- a font embedded whole: `subset: :none`, or `full_font: true` on a form
  field;
- a subset whose text used consecutive characters across a multiple of 256,
  such as U+00FF and U+0100.

The font's ToUnicode map, which tells a reader which character each glyph
is, then held a line that crossed a block of 256 codes, and Acrobat Reader
discards the **whole** map when one line does. Copied text came out as
private-use characters, U+100000 plus each character's code.

- **Since:** every release from 0.1.0.
- **Not detected by** veraPDF or PAC. pypdf, PDFium, pdf.js and mutool read
  such a map as intended.
- **In the committed examples:** 0.4.0 and 0.4.1's `archival_form.pdf`,
  which claims PDF/A-2a, PDF/A-2u and PDF/UA-1, was affected: in Acrobat
  Reader its page text did not copy, and its field values did not extract.
  `tagged_form.pdf`'s field font held the same lines.

Regenerate the affected documents. Every character maps to what it did
before; only the map's lines are split. A document whose font has no such
line is byte-identical to 0.4.1.

### Fixed

- **A ToUnicode `bfrange` line no longer crosses a block of 256.** A run of
  consecutive mappings ends where:
  - the next source code would start a new block, its bytes other than the
    last differing, which Adobe Technical Note 5411 §1.4.1 does not allow;
  - or the last byte of the destination, the UTF-16BE string, would pass
    255, which ISO 32000-1 9.10.3 leaves undefined.

  This covers non-BMP characters too, whose destination is a surrogate pair.
  `examples/output/tagged_form.pdf` and `archival_form.pdf` change, in their
  ToUnicode streams only. A test now checks every `bfrange` line of every
  committed example, and of documents built to straddle U+00FF/U+0100,
  U+03FF/U+0400 and U+1DFF/U+1E00, against both rules. Another checks that
  every code maps to what it did in 0.4.1.

## [0.4.1] — 2026-11-06

**In an encrypted document, images, form XObjects and form-field appearances
could not be decrypted by other readers.** Their stream data was written
unencrypted, or with only the strings inside it encrypted in place and
`/Length` left at the unencrypted size. A reader decrypting the file as ISO
32000-1 7.6.2 requires got nothing usable. pypdf 6.14.2 read those streams as
empty. MuPDF 1.28.2 and PDFium 156.0.8076.0 drew the page without them: no
image, no form XObject, and no field appearance. Images and their soft masks
were affected from 0.1.0, checkbox, radio-button and push-button appearances
from 0.2.0, and form XObjects and text, choice and signature-field
appearances, which are new in 0.4.0, in 0.4.0. Page content, embedded fonts,
ToUnicode CMaps, CIDToGIDMaps and XMP metadata were not affected. Regenerate
any encrypted document that holds one of these. Unencrypted output is
byte-identical to 0.4.0.

### Fixed

- **Every stream of an encrypted document is encrypted as a stream.** The
  encryption step took an object for a stream only when its writer had built
  it from exactly three parts: dictionary, data and `endstream`. Image, soft
  mask and form XObject bodies are built from more, so they were treated as
  dictionaries. Data holding no PDF string, such as an image or a checkbox
  appearance, was written in the clear. Data holding strings, such as a text
  field's appearance or a placed form XObject, had those strings encrypted in
  place, which made it longer than its `/Length`. Every stream writer now says
  that it wrote a stream, and the encryption step encrypts the data whole and
  sets `/Length` to the ciphertext's size, as it already did for page
  content. Strings in a stream's dictionary are encrypted as before.
  Every stream kind is tested by decrypting it with the test suite's own
  reader, which is written from ISO 32000-1 rather than from the encryptor, and
  comparing it with the unencrypted document. CI's Viewer job now also renders
  an encrypted and an unencrypted build of one document in PDFium and requires
  identical pixels (`scripts/viewer_encrypted.exs`,
  `scripts/encrypted_render_check.py`).

### Deprecated

This warns now and raises in 0.5.0:

- **An option `export/2` does not know** (W10). It was ignored without a word,
  so a misspelt `compres: false` exported the document as if nothing had been
  passed. `export/2`, and `save/3`, which passes its options to it, now warn
  once per call, naming every unknown key and the known ones:
  `export/2 got the unknown option :compres. Known options: :enforce. Unknown
  options are ignored now; this will raise in 0.5.0.` The option is still
  ignored, and the output does not change.
  *Migration:* remove the key, or correct its spelling. `:enforce` is the one
  option `export/2` takes.

### Documentation

- **The page span's `:byte_size`.** `Tincture.Telemetry` described
  `[:tincture, :page]`'s `:byte_size` as the size of the compressed content
  stream. Content streams are not compressed. It is the stream's size as
  written, its `/Length`.
- **Which streams are compressed.** The ROADMAP said every object is written
  uncompressed. The CIDToGIDMap and PNG image data, with a PNG's soft mask, are
  Flate-compressed already. It now says which streams are which, and that
  0.5.0 compresses the rest, except the XMP metadata.

## [0.4.0] — 2026-11-06

**Forms, completed.** Every form field carries its own appearance stream, so
it displays the same in every viewer and in print; text and choice fields may
use embedded fonts; a form can be tagged, each widget owned by a `Form`
structure element, as PDF/UA-1 requires; and archival documents may carry
form fields and signatures, so a form or a signed document can be PDF/A-2a
and PDF/UA-1 at once. Three new examples, an accessible form, an archival
form and a signed archival document, are validated by veraPDF in CI, which
now checks 17 claims. Form XObjects are a public primitive.

**This release breaks compatibility.** The 0.3.x deprecation warnings become
errors, and a few refusals are new. [Upgrading from 0.3.x](#upgrading-from-03x)
lists each one, with its message and what to do instead.

### Breaking

- **`stroke/1`, `fill/1`, `fill_even_odd/1`, `clip/1` and `clip_even_odd/1`
  raise with no open path.** *Migration:* pass the shape's own paint argument,
  `rectangle(pdf, x, y, w, h, :fill)` in place of
  `rectangle(pdf, x, y, w, h) |> fill()`, or open a path with `move_to/3`.
- **`add_page/1` and `set_page/2` raise while a content tag or an `artifact/2`
  block is open.** *Migration:* close the tag before changing page, and open
  a new one on the next page.
- **A `:figure` that draws nothing raises when it closes.** *Migration:* draw
  the figure's content inside the tag, or pass `bbox:`.
- **An unusable `:bbox` raises.** *Migration:* pass four numbers within the
  page, ordered, and only on `:figure`; or omit it and let the box be
  computed.
- **Drawing text, an image or a gradient, saving or restoring graphics state,
  or opening a content tag or an artifact, while a path is open raises.** It
  would be written inside the path, where PDF does not allow it. *Migration:*
  paint the path first, or draw the content before starting it.
- **Leaving a path unpainted raises,** at `add_page/1`, at `set_page/2` to
  another page, and at `export/1,2`, whatever `:enforce` says. *Migration:*
  paint it, or remove it.
- **Closing a content tag or an artifact while a path started inside it is
  still open raises.** Its end would be written inside the path, where PDF
  does not allow it. *Migration:* paint the path before the tag or artifact
  closes.
- **`Tincture.PDF.Structure`'s element type no longer has `:bbox_unknown`**
  (values `:no_content`, `:spans_pages`). Neither can occur now that a figure
  drawing nothing raises, and a page change inside a content tag, a figure
  included, raises. *Migration:* remove any match on them.
- **A standard-14 field value, option or push-button label that WinAnsi
  cannot encode raises** at `text_field/7`, `choice_field/7` or
  `push_button/7`. The field's appearance is drawn in the font's own
  encoding, which cannot hold the character. A line break in the value of a
  `multiline: true` text field is still allowed. *Migration:* use a font
  registered with `register_ttf_font/4` or `register_otf_font/4` for the
  field.
- **A choice field that is not `editable: true` raises when its `:value` is
  not one of its `:options`.** *Migration:* add the value to `:options`, or
  pass `editable: true`.
- **Text in an embedded font that the font cannot draw raises.** Every
  function that draws text, `text_paragraph/6` and the `Tincture.Layout`
  functions included, raises `ArgumentError` once per call, naming each
  character the font has no glyph for and its code point: `font "Sans" has
  no glyph for "✓" (U+2713), which is drawn as a blank.` A default-ignorable
  code point is still not counted, and the standard 14 fonts are not checked.
  *Migration:* register a font that covers the character, or remove it.
- **A font without a readable character map is refused at registration.**
  `register_ttf_font/3,4` and `register_otf_font/3,4` raise `ArgumentError`
  for a font with no `cmap` data Tincture can read, naming the file and the
  cause: no `cmap` table, a table header that does not parse, no subtable in
  a format Tincture reads (a font whose only subtable is format 14, for
  example), or a subtable that maps nothing. They also raise for an `OTTO`
  file whose tables do not parse, which was registered with default widths
  until now. Such a font never drew correctly. With no `cmap`, glyphs were
  chosen as glyph = character code, and the widths written with them, so
  Latin text was drawn with the wrong spacing, other text with the wrong
  glyphs, and text extraction, which reads the correct `ToUnicode` map,
  disagreed with what was shown. No validator rule catches the wrong glyphs.
  `text_at_with_fallback/4,5,6` and `text_at_rotated_with_fallback/5,6,7`
  consulted the font's OS/2 Unicode and code page ranges for such a font, and
  no longer have any such font to consult. *Migration:* use a TrueType or
  OpenType font with a Unicode `cmap` subtable (format 4 or 12).
- **In a tagged document, a form field with no tooltip is refused at export.**
  `export/1,2` reports `:field_without_description` (ISO 14289-1 clause
  7.18.1) for each field whose `:tooltip` is missing or blank, a radio group
  once, following `:enforce` like the other PDF/UA checks; so does
  `pdf_ua_violations/1`. The tooltip is written as `/TU`, the name a screen
  reader announces for the field. A push button's or signature field's
  `:label` is drawn text, not a tooltip. *Migration:* pass `tooltip:`.
- **In a tagged document, a form field created outside every `tag/4` scope
  is refused at export,** as `:field_outside_structure` (clause 7.18.4). Its
  widget has no `Form` element to own it, so a reader navigating by structure
  cannot reach it. *Migration:* create the field inside the element that
  describes it, such as the `:p` that draws its label.
- **A tagged document with no language is refused at export,** as
  `:language_missing` (clause 7.2). A tagged document claims PDF/UA-1 in its
  metadata, and without `set_language/2` it has no catalog `/Lang`: veraPDF
  fails it on rule 7.2-34 as soon as it draws text, on 7.2-25 for a form
  field's tooltip and on 7.2-33 for a metadata title, and a screen reader
  guesses which language to pronounce it in. An element's `:lang` refines
  the document's language and does not replace it. *Migration:* call
  `set_language/2`.
- **A tagged document with no title is refused at export,** as
  `:title_missing` (clause 7.1). A tagged document claims PDF/UA-1 in its
  metadata, and without a `:title` from `set_metadata/2` its XMP has no
  `dc:title`: veraPDF fails it on rule 7.1-9, and a reader has no title to
  announce in place of a file name. A blank title counts as none.
  *Migration:* pass `title:` to `set_metadata/2`.

Each refusal above, except the three below, warned in a 0.3.x release first,
so code that runs without those warnings is unaffected by it;
[Upgrading from 0.3.x](#upgrading-from-03x) names the release. The removal of
`:bbox_unknown` follows from the figure and page-change refusals.

The refusal of a font without a readable character map has no warning
release first. This is a deliberate, recorded exception to the rule that
nothing breaks without a warning: the rule protects output that is correct,
and no correct output was found. Every case measured draws wrong, no example
uses such a font, and 0.3.x releases have stopped except for data-corrupting
defects.

The refusals of a tagged document with no language and of one with no title
have no warning release first either, for the same reason: such a file
claims a PDF/UA conformance it does not have, so there is no correct output
to protect.

### Added

- **Form XObjects: content drawn once and placed many times.**
  `form_xobject/5` draws the content in a callback, and
  `place_form_xobject/4` and `/5` put it on the current page, at a scale or
  fitted to a width or height:

  ```elixir
  pdf
  |> Tincture.form_xobject(:stamp, 200, 40, fn pdf ->
    pdf |> Tincture.text_at(4, 14, "APPROVED") |> Tincture.rectangle(0.5, 0.5, 199, 39, :stroke)
  end)
  |> Tincture.place_form_xobject(:stamp, 72, 600, scale: 0.5)
  ```

  The file holds the content as one object however many times it is placed.
  Inside the callback only drawing is allowed, and it starts from a fixed
  state. The XObject cannot open a tag, so it may be placed inside any number
  of structure elements.
- **Form fields may use embedded fonts.** `text_field/7` and
  `choice_field/7` accept a font registered with `register_ttf_font/4` or
  `register_otf_font/4`. A field a viewer lets someone type into is refused
  unless its font is embedded whole, with the new `full_font: true` option or
  a font registered with `subset: :none`, and unless the font's licence (OS/2
  `fsType`) allows editable embedding. A font used by both page text and a
  field is embedded once. `push_button/7` and `signature_field/7` accept one
  too, for the caption and the label, subset to their characters. Checkboxes
  and radio buttons, which draw no text, keep the standard 14.
- **`:label` and `invisible: true` on `signature_field/7`.** `:label` draws
  one line of text in the field's appearance, such as
  `"Signed by A. Lovelace"`, in the field's `:font` and laid out as a
  single-line text value; the appearance is written before signing, so the
  label lies inside the signed bytes. `invisible: true` writes a zero
  rectangle and no appearance; with a `:label`, or with any non-zero
  position argument, it raises.
- **`:align` on `text_field/7` and `choice_field/7`**: `:left` (the
  default), `:center` or `:right`, written as `/Q` and applied in the field's
  appearance.
- **A field drawn with an embedded font that lacks a glyph raises.** A text
  value, a choice option, a push-button caption or a signature label with a
  character the field's embedded font has no glyph for raises at the call,
  naming each such character: the font would draw it as a blank. Fields with
  embedded fonts are new in this release, so no existing call is affected.
- **`examples/archival_form.exs`**, an interactive form claiming PDF/A-2a,
  tagged, so a PDF/UA-1 document too: every field PDF/A allows, each widget
  owned by a `Form` element inside the paragraph that draws its label,
  validated by veraPDF in CI at PDF/A-2a, 2b and 2u and at PDF/UA-1.
- **`examples/tagged_form.exs`**, an accessible form claiming PDF/UA-1: one
  of each field type, a push button with a URL action and a labelled
  signature field included, each widget owned by a `Form` element and each
  field with a tooltip, validated by veraPDF in CI at PDF/UA-1. A CI step
  traces each widget's ownership in the bytes of both tagged forms
  (`scripts/trace_widget_ownership.py`).
- **`examples/signed_archival.exs`**, a signed archival document claiming
  PDF/A-2a, tagged, so a PDF/UA-1 document too: a visible signature field
  with a label in an embedded font, its widget owned by a `Form` element,
  signed with a detached PKCS#7 signature. Validated by veraPDF in CI at
  PDF/A-2a, 2b and 2u and at PDF/UA-1, which brings the claims CI checks to
  17; CI verifies its signature with openssl and rejects a tampered copy, as
  for `signed.pdf`.

### Changed

- **Form fields in tagged documents are in the structure tree.** Each widget
  of a field created inside a `tag/4` scope is owned by a `Form` structure
  element of its own, appended to the element open at the call, as ISO
  14289-1 clause 7.18.4 requires: the element names the widget through
  `/OBJR`, and the widget carries `/StructParent`, which the parent tree maps
  back to the element. A radio group gets one `Form` element per button. A
  `Form` directly in `:document`, `:part`, `:article`, `:section` or `:div`
  carries `/Placement /Block`. Tagged documents with form fields change
  bytes; untagged documents, and tagged documents without form fields, do
  not. `tag/4` refuses `:form`, which the field calls create themselves.
- **Text, choice and signature fields are allowed in PDF/A documents.**
  `export/2` no longer refuses a document that declares PDF/A for carrying
  them: each carries its own appearance. A field that draws text must use an
  embedded font; a text, choice or labelled signature field in one of the
  standard 14 is refused, naming the field. Push buttons are still refused,
  and the message now gives both reasons: a widget may not carry an action,
  and a button's appearance must be a dictionary of states.
- **In a document that declares PDF/A, fields that draw no text name no
  font.** A checkbox, a radio group or a signature field without a label
  writes no `/DA`, the form writes no document-level `/DA`, and `/DR` lists
  only the embedded fonts the fields draw with, or is left out when none
  does. Such documents no longer name Helvetica, which they never drew with
  and did not embed. Nothing they draw changes.
- **A default-ignorable character the font lacks is not drawn.** A zero-width
  joiner, a word joiner, a soft hyphen, a bidi control or another of
  Unicode's Default_Ignorable_Code_Point characters that an embedded font has
  no glyph for is left out of the text drawn, on a page and in a field's
  appearance, rather than written as glyph 0; it is measured as left out,
  too. So it no longer appears in the page's `ToUnicode` map, and text
  extracted from the page does not contain it. A field's value keeps it. One
  the font has is drawn as before, and so is a variation selector the font's
  format 14 cmap lists.
- **Every text and choice field carries its own appearance.**
  `/NeedAppearances` is no longer written, and text and choice fields get a
  generated `/AP` stream, so they display the same in every viewer, and in
  print and thumbnails. A password field's appearance is empty. `form.pdf`
  and every form with a text or choice field change bytes.
- **A bordered text or choice field declares its border.** It writes
  `/MK << /BC [0 0 0] >>`, the colour its appearance strokes the border in,
  and `/BS << /W w >>`, the border's width, beside the existing `/Border`. A
  viewer that draws a new appearance after an edit keeps the border: PDFium
  drops it without these entries. Nothing else from `/MK` is written, and an
  unbordered field writes neither.
- **A visible signature field carries its own appearance**: an empty one, or
  with `:label` one line of text. Every document with a visible signature
  field changes bytes, `signed.pdf` included.
- **The push-button caption uses the form's font object.** Its appearance
  references `/DR`'s font under the `/DA` alias rather than an inline `/Helv`
  dictionary, and its face's border colour is written `0.6` rather than
  `0.60`; the drawn caption is unchanged. A caption in a font other than
  Helvetica is now named by its own alias, such as `/Courier`, where it was
  always named `/Helv`.
- **A push button declares what its appearance draws.** The widget writes
  `/MK << /BC [0.55 0.57 0.6] /BG [0.93 0.93 0.94] >>` and `/BS << /W 0.75 >>`
  beside `/MK /CA`, and its `/DA` names the size the caption is drawn at
  rather than `0`. Acrobat Reader draws a button anew from these entries when
  it loses focus or the form is reset; without them it drew the button with
  no face, no frame and a caption of its own size.
- **A bordered signature field declares its border.** As a bordered text
  field does: `/MK << /BC [0 0 0] >>` and `/BS << /W w >>`, beside the
  existing `/Border`, for a viewer or signing tool that draws a new
  appearance.
- **A list box scrolls to its selected option.** `/TI` is written when the
  selected option would otherwise be below the visible rows.
- **Signing an encrypted document raises a clear error.** `sign/3` and
  `encrypt/2` refuse to be combined, naming the combination, at the call
  that creates it. Before, `export/2` failed with an internal message. The
  combination never produced a file in any release.

### Fixed

- **Identical structure elements are written as separate objects.** Two
  elements equal in every respect, such as two empty `:section` scopes on
  one page, were written as one object listed twice in their parent's `/K`,
  and the other was unreachable. Two sections each holding only a form field
  were such a pair. No veraPDF rule reports it. Each element is now its
  own object, reachable once.
- **A fallback chain falls back for a character the font maps to glyph 0.**
  `text_at_with_fallback/5,6` and `text_at_rotated_with_fallback/6,7` took a
  font whose cmap lists a character with glyph 0, the font's placeholder, as
  supporting it, so the character stayed in that font and was drawn as a
  blank instead of in a later font that has it. Such a font, typically one
  with a format 0 cmap, now counts as lacking the character, as the
  missing-glyph check does.
- **A font embedded whole is no longer named as a subset.** Under
  `subset: :used_text` (the default) or `:ascii_basic`, `/BaseFont` and
  `/FontName` carried a six-letter subset tag even when subsetting fell back
  to embedding the whole font: a TrueType font without `glyf` and `loca`, one
  whose composite glyphs do not resolve, an OpenType font whose `CFF ` table
  cannot be subset, or any font whose subset is no smaller. ISO 32000-1
  9.6.4 reserves the tag for a font program that is a subset. The tag is now
  written only when the embedded program is one.

<a id="upgrading-from-03x"></a>

### Upgrading from 0.3.x

Each change that can stop 0.3.x code from working as before, with what it
raises (or does instead), the 0.3.x release whose deprecation warning
announced it, and what to do. Every raise is an `ArgumentError`.

**What raises now:**

| What raises now | The message begins | Warned since | What to do instead |
|---|---|---|---|
| `stroke/1`, `fill/1`, `fill_even_odd/1`, `clip/1` or `clip_even_odd/1` with no open path | `Tincture.stroke/1 was called with no open path, so there is nothing to paint.` | 0.3.4 | Pass the shape its own paint argument, `rectangle(pdf, x, y, w, h, :fill)`, or open a path with `move_to/3` |
| `add_page/1` or `set_page/2` while a content tag or an `artifact/2` block is open | `Tincture.add_page/1 was called while tag(:p, ...) is open on page 1.` | 0.3.4 | Close the tag before changing page, and open a new one on the next |
| A `:figure` that draws nothing, with no `:bbox` | `Tincture.tag(:figure, ...) with alt text "…" on page 1 draws nothing, so it has no bounding box.` | 0.3.4 | Draw the figure's content inside the tag, or pass `bbox:` |
| A `:bbox` that is not four numbers, is not ordered, lies outside the page, or is given on a tag other than `:figure` | `Tincture.tag/4: :bbox must be {left, bottom, right, top}, four numbers` (or `… lies outside the page's MediaBox`, `… is only used on :figure`) | 0.3.4 | Pass four ordered numbers within the page, on `:figure` only, or omit it |
| Drawing text, an image or a gradient, saving or restoring graphics state, or opening a content tag or an artifact while a path is open | `Tincture.text_at/4 was called while a path is open, so the text would be written inside the path` | 0.3.8 | Paint the path first, or draw the content before starting it |
| A path left unpainted at `add_page/1`, at `set_page/2` to another page, or at `export/1,2` | `Tincture.export/1 was called while a path is open on page 1 that nothing has painted.` | 0.3.8 | Paint the path, or remove it |
| Closing a content tag or an artifact while a path started inside it is open | `Tincture.tag/4 closed tag(:p, ...) with a path still open` | 0.3.9 | Paint the path before the tag or artifact closes |
| A text field value, choice option or push-button label in a standard-14 font, with a character WinAnsi cannot encode | `text field "full_name" uses the standard font "Helvetica", which cannot draw "Ε" (U+0395): its encoding is WinAnsi.` | 0.3.6 | Use a font registered with `register_ttf_font/4` or `register_otf_font/4` for the field |
| A choice field that is not `editable: true`, whose `:value` is not one of its `:options` | `choice field "currency" has the value "EUR", which is not one of its options.` | 0.3.10 | Add the value to `:options`, or pass `editable: true` |
| Text in an embedded font that has no glyph for one of its characters, from any function that draws text | `font "Sans" has no glyph for "✓" (U+2713), which is drawn as a blank.` | 0.3.13 | Register a font that covers the character, or remove it |
| Registering a font with no character map Tincture can read, or an `OTTO` file whose tables do not parse | `font file "…" has no character map (cmap) that Tincture can read` (or `… is not a readable OpenType font`) | none | Use a TrueType or OpenType font with a Unicode `cmap` subtable (format 4 or 12) |
| Exporting a tagged document with a form field without `:tooltip` | `this document is tagged, which claims PDF/UA structure, but does not meet it:`, then `a text field "full_name" on page 1 has no tooltip.` | 0.3.6 | Pass `tooltip:` |
| Exporting a tagged document with a form field created outside every `tag/4` scope | the same first line, then `a text field "full_name" on page 1 is not in the structure tree.` | 0.3.6 | Create the field inside the element that describes it, such as the `:p` that draws its label |
| Exporting a tagged document with no language | the same first line, then `the document has no language.` | none | Call `set_language/2` |
| Exporting a tagged document with no title | the same first line, then `the document has no title.` | none | Pass `title:` to `set_metadata/2` |

The four export refusals for tagged documents follow `:enforce`, as the
other PDF/UA checks do, and `pdf_ua_violations/1` lists them as
`:field_without_description`, `:field_outside_structure`,
`:language_missing` and `:title_missing`. Three of the refusals had no
warning release first, as recorded under Breaking: the font without a
readable character map, and the tagged document with no language or no
title.

**What changes without raising:**

| What changes | Before | Now | What to do |
|---|---|---|---|
| Text and choice fields | `/NeedAppearances true` in the form, and no appearance stream | each field carries its own `/AP`, and the flag is not written | nothing, unless code reads the flag |
| A push button's widget | `/MK << /CA (…) >>` only | `/MK` also holds `/BC` and `/BG`, with `/BS << /W 0.75 >>` | nothing, unless code matches the widget's bytes |
| A document that declares PDF/A | `pdf_a_violations/1` and `export/2` refused text, choice and signature fields (`:value_rendered_field`, `:signature_field`) | those fields are allowed, and the two rules are gone; a field that draws text in a standard-14 font is refused as an unembedded font | remove matches on the two rules |
| Form fields in a tagged document | widgets outside the structure tree | each widget is owned by a `Form` element; `tag/4` refuses `:form` | create fields inside a `tag/4` scope, and do not pass `:form` to `tag/4` |
| A default-ignorable character an embedded font lacks, such as a zero-width joiner | drawn as glyph 0, with a zero width | left out of the text drawn and of its `ToUnicode` map; the undocumented `Tincture.PDF.Ops.default_ignorable?/1` moved to an internal module | nothing |
| A font embedded whole under `subset: :used_text` or `:ascii_basic` | named with a subset tag, `ABCDEF+Name` | named without one, as ISO 32000-1 9.6.4 requires | nothing, unless code matches the tag |

One change is to a type only: `Tincture.PDF.Structure`'s element type no
longer has `:bbox_unknown` (values `:no_content`, `:spans_pages`), which
neither refusal above leaves a way to produce. Remove any match on it.

## [0.3.13] — 2026-11-02

**Text in an embedded font that the font cannot draw was drawn as blanks,
silently.** A character the font has no glyph for was written as glyph 0,
the font's placeholder, and drawn as a blank. This affected every release
from 0.1.0 to 0.3.12, and a validator does not name it: veraPDF's PDF/A-2b
profile passed one such file, and failed another only on a glyph width
(clause 6.2.11.5). 0.3.13 warns, naming each such character, and 0.4.0 will
refuse it. No output byte changes.

The release also corrects the documentation of the reset action, and
documents what a submit action sends.

### Deprecated

This warns now and raises in 0.4.0:

- **Text in an embedded font that has no glyph for one of its characters.**
  Every function that draws text warns once per call, naming each such
  character and its code point: `font "Sans" has no glyph for "✓" (U+2713),
  which is drawn as a blank.` `text_paragraph/6` and the `Tincture.Layout`
  functions, which draw word by word, warn once for the whole call. A
  default-ignorable code point (Unicode's Default_Ignorable_Code_Point, such
  as a variation selector, a zero-width joiner or space, or a soft hyphen) is
  not counted: it has no visible glyph of its own. The standard 14 fonts are
  not checked.
  *Migration:* register a font that covers the character, or remove it.

### Documentation

- **`:reset` restores each field's initial value.** `push_button/7`
  documented it as clearing every field. A reset sets each field to its
  default value, and Tincture writes a field's initial value as its default,
  so a field created with `:value` gets that value back, and only a field
  created without one is emptied.
- **What a submit sends.** `push_button/7` gains a section on
  `{:submit, url}`: an HTTP POST in HTML form format, with each field's name
  and value, leaving out fields with no value, push buttons and fields
  created with `no_export: true`. It records what Acrobat Reader 26.2 was
  observed to do: it asks before connecting to an untrusted host, it reports
  an HTML reply as an error, and it sends a value outside ASCII in a Windows
  code page with no charset. PDFgear 2.1.16 runs no form actions.

## [0.3.12] — 2026-10-30

**A page that used no fonts, images or other resources was written without
the `/Resources` entry ISO 32000-1 requires.** This affected every release
from 0.1.0 to 0.3.11. Viewers repair the omission silently, and veraPDF's
PDF/UA-1 and PDF/A-2b profiles pass a document that has it, so nothing
reported it. This is a conformance fix. **Regenerate documents that a strict
PDF processor reads.**

### Fixed

- **Every page carries `/Resources`.**
  - ISO 32000-1 Table 30 makes the entry required, and gives the value for a
    page that needs nothing: "If the page requires no resources, the value
    of this entry shall be an empty dictionary." Omitting it means the
    resources are inherited from the page tree, and Tincture's `/Pages`
    carries none.
  - The pages affected were those whose content used no font, image, form
    XObject, graphics state or shading: a blank page, a page of paths only,
    a page holding only form fields, a page holding only links. Each is now
    written with `/Resources << >>`.
  - Every other page is unchanged. A document with no such page is
    byte-identical.

## [0.3.11] — 2026-10-29

**In Adobe Acrobat Reader, a value typed into a form field disappeared as
soon as the field lost focus.** This affected every text and choice field,
in every release from 0.1.0 to 0.3.10. **Regenerate any form that is meant to
be filled in Acrobat Reader.**

The files were valid PDF. ISO 32000-1 allows what Tincture wrote, so this is
a compatibility fix for Acrobat Reader, not a conformance fix. PDFium and
PDFgear drew the values with either form.

### Fixed

- **A form's fonts are written as objects of their own.**
  - Until now, each font in the form's default resources (`/DR`) was
    written as a dictionary inline. ISO 32000-1 7.3.10 permits this: "the
    semantics are equivalent".
  - But Acrobat Reader (observed in 2026.002.22031) does not draw the value
    of a field whose font is given that way. The value shows only while the
    field has focus.
  - Each field font is now one object, which `/DR` references. The font
    dictionary itself is unchanged.
  - Every document with a form field changes bytes. A document without one
    is byte-identical.

### Documentation

- **`examples/form.exs` lays out its labels by one rule.** Each label's
  baseline sits 4 pt above the top of its field. Before, the gap ranged from
  0 to 16 pt, and the Account section's labels touched the section's rule.
  The signature field is now the width of its column. It used to be 22.5 pt
  wider, and overlapped the Date field beside it by 2.5 pt.
  `examples/output/form.pdf` is regenerated.

### Infrastructure

- **Timing assertions run in a CI job of their own.**
  - The benchmark tests that assert measured wall-clock values are tagged
    `:benchmark`. They are excluded from `mix test` and run by a separate
    Benchmark job with `mix test --only benchmark`.
  - The typography ratio check failed intermittently under a parallel test
    run. It measured two iterations with no warm-up. It now warms up for 50
    iterations and measures 50, against a limit of 300 rather than 150.

## [0.3.10] — 2026-10-23

Three form defects are fixed. One of them is visible:

- **A push-button label with an accented character, such as "Größe", was
  drawn wrong** in any static render: printing, thumbnails, server-side
  rasterising, and viewers that use the button's own appearance. Every
  release from 0.2.0 has the defect. **Regenerate any form whose
  push-button labels use characters outside 7-bit ASCII.**
- **Regenerate a form with `sort: true`** if its options should appear
  sorted. Until now they appeared in the order given.

A new warning covers a non-editable choice field whose value is not one of
its options.

### Fixed

- **A push-button caption is written in WinAnsi, the encoding of the font
  that draws it.** A label with characters 128–255, such as "Größe", was
  written as UTF-16 under a WinAnsi font, so a static render showed the byte
  order mark and spaced-out letters ("þÿ G r ö ß e"). ASCII labels are
  unchanged. A label WinAnsi cannot encode, such as Greek, keeps its old
  bytes and its warning, and raises in 0.4.0.
- **`sort: true` sorts the options.** `choice_field/7` set the Sort flag but
  wrote the options in the order given, and a conforming viewer shows them
  in the order written (ISO 32000-1 Table 230). They are now written
  sorted, alphabetically ignoring case, with the exact text breaking ties.
  The value is unchanged. Every release from 0.1.0 has the defect.
- **The form's default appearance names only a font the form provides.**
  The document-level `/DA` named Helvetica even when no field used it, and
  so `/DR` did not contain it. ISO 32000-1 12.7.3.3 requires the font to be
  in `/DR`. It is now written only when some field uses Helvetica; every
  field carries its own `/DA` either way, so nothing a viewer draws changes.
  Every release from 0.1.0 has the defect.

### Deprecated

This warns now and raises in 0.4.0:

- **A choice field that is not `editable: true`, whose `:value` is not one
  of its `:options`.** Such a field can only hold one of its options, and
  0.4.0 draws the value into the field's appearance. *Migration:* add the
  value to `:options`, or pass `editable: true`.

## [0.3.9] — 2026-10-22

No output changes, and one new warning: a tag or artifact that closes while a
path started inside it is still open.

### Deprecated

This warns now and raises in 0.4.0:

- **Closing a tag that marks content, or an artifact, while a path started
  inside it is still open.** Its end is written inside the path, where PDF
  does not allow it. *Migration:* paint the path before the tag or artifact
  closes.

## [0.3.8] — 2026-10-22

A shape drawn with `paint: :none` now leaves its path open, as its
documentation said, so a following `fill/1` fills it, a following `stroke/1`
strokes it, and a following `clip/1` clips to it. Before, the path was ended
at once and none of them did anything. Every release from 0.2.0, which
introduced `:none`, to 0.3.7 has the defect. **Regenerate any document that
uses `paint: :none`.**

### Fixed

- **`paint: :none` leaves the path open.** A rectangle, line or circle drawn
  with `paint: :none` was ended immediately, so `fill/1`, `stroke/1` or
  `clip/1` after it had no path: nothing was filled or stroked, and no clip
  was set. It is now painted or clipped by the next painting call.
- **Colour and line settings between a path and its paint are written
  before the path.** `set_stroke_color/2`, `set_fill_color/2`,
  `set_line_width/2`, `set_line_cap/2`, `set_line_join/2`, `set_dash/3`,
  `set_miter_limit/2` and `set_alpha/1,2`, called while a path is open, were
  written inside the path, where PDF does not allow them. They are now
  written before it, which the PDF specification permits, and they apply to
  the path's paint as before.
- **A font's OS/2 `fsType` is read as the OpenType specification defines
  it.** In an OS/2 table of version 0 to 2 the permissions may be combined,
  and the least restrictive applies: a font that sets Restricted License
  together with Preview & Print or Editable is no longer read as Restricted
  License, so it no longer warns, and is no longer refused under
  `enforce_embedding_permissions: true`. From version 3 the permissions are
  exclusive, and a font that combines them anyway is still read by the most
  restrictive.

### Deprecated

Each of these warns now and raises in 0.4.0:

- **Drawing text, an image or a gradient, saving or restoring graphics
  state, or opening a tag that marks content or an artifact, while a path is
  open.** It is written inside the path, where PDF does not allow it. Paint
  the path first, or draw this before starting it.
- **Leaving a path unpainted** at `add_page/1`, at `set_page/2` to another
  page, or at `export/1,2`. The path is ended without painting, as `n`. Paint
  it, or remove it.

## [0.3.7] — 2026-10-20

**Encrypted documents stored some strings wrongly.** In a document encrypted
with `encrypt/2`, a string containing a control character, such as a line
break or a tab, was stored with that character replaced by its escape code, so
a reader showed `\012` where the line break should have been. Only encrypted
documents are affected, and in them only strings outside the page content that
contain a byte from 0 to 31 or 127. Text drawn on a page is not affected, and
neither is a string that also contains a non-ASCII character, such as an
accented letter, because that is written in another form. Every release from
0.1.0 to 0.3.6 has the defect. **Regenerate any encrypted document whose
strings contained such characters.** The most likely case is a form with a
pre-filled multiline text field, whose value holds line breaks.

### Fixed

- **Control characters in the strings of an encrypted document.** Document
  metadata, bookmark titles, links and their descriptions, form fields (names,
  values, options, tooltips and button captions) and structure attributes
  (alternative text, actual text, titles, languages and identifiers) now keep
  bytes 0 to 31 and 127 when the document is encrypted. Each is checked by
  reading the encrypted document back with a reader written independently from
  ISO 32000-1. Unencrypted output is unchanged: every example exports to the
  same bytes as with 0.3.6.

## [0.3.6] — 2026-10-20

**No output changes.** Every document exports to the same bytes as with
0.3.5. Three new warnings announce what 0.4.0 refuses in forms. Each warns and
carries on.

### Deprecated

Each of these warns now and raises in 0.4.0:

- **A form field with no `:tooltip` in a tagged document.** Export warns once
  for each such field; a radio group is one field. The tooltip is written as
  `/TU`, the name a screen reader announces for the field. *Migration:* pass
  `tooltip: "..."` to every field function in a tagged document.
- **A form field created outside every `tag/4` scope in a tagged document.**
  Export warns once for each such field. 0.4.0 places every field in the
  structure tree, under the element that is open when the field is created,
  and a field with none open has no place there. *Migration:* create the field
  inside a `tag/4` scope, for example `:section` or `:div`.
- **A text field, choice field or push button whose value, options or label
  uses a character WinAnsi cannot encode, with a standard-14 font.** The field
  call warns, naming the first such character. 0.4.0 draws the value into the
  field's appearance itself, and a standard-14 font is written with WinAnsi
  encoding. Line breaks in a multiline text value are not affected; in a
  single-line value, an option or a label, a line break warns like any other
  character. *Migration:* keep the value WinAnsi-encodable; from 0.4.0,
  register an embedded font for the field.

### Documentation

- **`examples/signed.exs` prints how to verify the signature.** It now names
  `scripts/extract_signature.exs` and the `openssl cms -verify` command, as
  `examples/README.md` does, in place of `openssl asn1parse`.

## [0.3.5] — 2026-10-20

**Documentation only. No behaviour changes, and no output changes.** 0.3.4's
documentation made claims that were not true of the code; this release
corrects them.

### Documentation

- **Signature verification is described as it is done.** 0.3.4's README and
  ROADMAP said signatures pass `openssl cms -verify` in the test suite. They
  were verified there by an independent Elixir verifier, and for SHA-256 only:
  SHA-384 and SHA-512 signatures were checked for being well-formed, not
  verified. The test suite now verifies all three digests, and checks that
  altering the document breaks each. CI now also verifies `signed.pdf` with
  `openssl cms -verify` on every commit, and checks that a tampered copy fails.
  That checks the signature's integrity only, since the example's certificate
  is self-signed and chain trust is not checked. `Tincture.PDF.CMS`'s docs
  made the same claim, and are corrected the same way.
- **`set_pdf_a/2` no longer says a declared level is not enforced.** It is:
  `export/2` refuses a document that breaks a PDF/A rule Tincture can see,
  unless given `enforce: false`, as `export/2` and `Tincture.PDF.Archival`
  already said. The docs now list what is refused.
- **`export/2`'s `:enforce` option no longer says it applies only to PDF/A.**
  It also governs the PDF/UA checks on a tagged document, which `export/2`
  has refused since 0.3.0 when they fail.
- **`signature_field/7` no longer says Tincture does not apply signatures.**
  `sign/3` has applied them since 0.2.0. The docs now point to it, and say that
  a signature field shows nothing in a static render and is refused in a
  document that declares PDF/A.
- **Digital signatures are no longer listed under 0.1.0.** They first shipped
  in 0.2.0; the 0.1.0 entry now says so.
- **`add_page/1` and `set_page/2` document the 0.3.4 warning.** Changing page
  while a content tag or an `artifact/2` block is open warns, and raises from
  0.4.0. Their docs did not say so.
- **Every other statement that something is verified now names its evidence,
  or no longer claims to be verified.** Each was checked against a CI step, a
  test, or veraPDF 1.30.2's profiles:
  - Viewer behaviour for links between documents (SumatraPDF, Edge, Firefox,
    macOS Preview) is described as observed by hand at 0.3.2 and 0.3.3, not as
    verified.
  - The encryption docs no longer list readers that support the output; no
    reader is run against it. They say what is checked: the test suite
    decrypts the output with an independent implementation of the
    specification's algorithms. They no longer name `qpdf --decrypt`, which
    nothing runs.
  - Statements about what veraPDF checks cite the rule: PDF/UA-1 7.1-3 for
    untagged content, 7.18.5-1 and 7.18.5-2 for links, and 7.3-1 for figures.
  - The ROADMAP said an absent `/CIDSet` passes PDF/A-1 validation. It does
    not: PDF/A-1 requires one (PDFA-1B 6.3.5-3). Only PDF/A-2 makes it
    optional.
  - The README's test and coverage figures name the release they were measured
    at. The count of Credo findings exempted inline, given as 70, is no longer
    quoted.
  - `Tincture.PDF.Archival` no longer says every rule was confirmed against
    veraPDF, or that checkboxes and radio buttons are fine for PDF/A. Tincture
    does not refuse them, but no validated document carries one.
  - `Tincture.PDF.Sign` said altering any byte breaks a signature. Bytes inside
    the `/Contents` string are excluded from what is signed.
  - The ROADMAP no longer lists telemetry as checked by an independent tool, or
    says that everything done was checked against a validator.
  - `RELEASE.md` no longer says `mix check` is every gate CI runs; the
    absolute-path check is listed beside it. It gives the right reason
    `signed.pdf` changes on every run: a new key, not the signing time.

### Infrastructure

- **CI verifies `signed.pdf` with `openssl cms -verify`, and fails if the
  committed example documents differ from the ones it validates.**

## [0.3.4] — 2026-10-19

**No document that exports with 0.3.3 fails to export with this release, and
none renders differently.** Every new check warns and carries on; the
behaviours that warn are listed under Deprecated, and become errors in 0.4.0.

### Added

- **`:bbox` on `tag(:figure, …)`.** `{left, bottom, right, top}` in points,
  the rectangle enclosing the figure's visible content, written as given in
  place of the computed one.

### Changed

- **`stroke/1`, `fill/1`, `fill_even_odd/1`, `clip/1` and `clip_even_odd/1`
  with no open path no longer write an operator.** The operator was invalid
  there and ignored by viewers, so the page looks the same and the file is now
  valid. The call warns; see Deprecated.

### Deprecated

Each of these warns now and raises in 0.4.0:

- **`stroke/1`, `fill/1`, `fill_even_odd/1`, `clip/1` or `clip_even_odd/1`
  with no open path.** Pass the shape's own `paint` argument instead, or start
  a path with `move_to/3`.
- **`add_page/1` or `set_page/2` while a content tag or an `artifact/2` block
  is open.** Its marked content would begin on one page and end on another.
  Close the tag before changing page.
- **A `:figure` that draws nothing and has no `:bbox`.** It has no bounding box
  to write.
- **A `:bbox` that is not four numbers, has `left >= right` or
  `bottom >= top`, lies outside the page, or is given on a tag other than
  `:figure`.** It is ignored, as `tag/4` has always ignored options it does
  not use, and the box is computed instead.

### Fixed

- **Tagged figures carry a bounding box, and inline elements placed at block
  level declare it.** A `:figure` now gets the `/BBox` of what it draws, text
  included, and a `:link`, `:note`, `:figure` or other inline element placed
  directly in a `:document`, `:section` or similar grouping element gets
  `/Placement /Block`, so screen readers and reflow lay them out correctly.

- **A shape piped into `stroke/1` or `fill/1` was painted wrongly.** `line/6`,
  `rectangle/6` and `circle/5` already paint with `:stroke` by default, so a
  following `stroke/1` wrote a painting operator with no path (invalid PDF
  syntax that viewers ignore), and a following `fill/1` filled nothing, leaving
  only the outline. The examples did the former and no longer do; code that
  used either pattern should pass the shape's own `paint` argument (`:fill`,
  `:stroke` or `:fill_and_stroke`) instead.

- **The package no longer ships a stray partial file,**
  `priv/hyphen/original_tex/.!62084!nohyphbx.tex`, a truncated copy of
  `nohyphbx.tex` that nothing read.

### Documentation

- **Every conformance statement names its tool, version and where it ran.**
  The README, ROADMAP and examples now say "passes veraPDF 1.30.2 in CI on
  every commit", with the rule and check counts each document had at 0.3.4,
  rather than a bare "compliant". PAC, a second and independent PDF/UA checker,
  is listed alongside veraPDF: an audit on 2026-10-19 of the five PDF/UA
  examples found what is fixed above, and now reports 0 errors and 0 warnings
  on each. What it still notes, and that it was run by hand once, is recorded
  in the ROADMAP.

## [0.3.3] — 2026-10-18

### Changed

- **`bidi: :basic` resolves neutral tokens in linear time.** Each space or break
  used to scan the whole line on both sides for the nearest strong direction,
  which is quadratic in the tokens on a line. One pass in each direction now
  gives the same result. Only very long lines see a difference; output is
  unchanged.

- **ToUnicode range compaction no longer copies its accumulators per run.**
  Output is unchanged byte for byte.

### Fixed

- **A link to another file with no page now carries the required `/D`.**
  `{:file, path}` wrote a `/GoToR` action without the destination ISO 32000-1
  Table 200 marks as required. It now writes `/D [0 /XYZ null null null]`,
  opening the target at its first page with position and zoom left to the
  reader. Links of the form `{:file, path, page}` are unchanged.

### Documentation

- **Every public function in a documented module now has a doc.** Nineteen
  had a spec and nothing else, among them `Layout.Template`, `Layout.Table.render/6`,
  `Layout.Box`, `Typography.layout_paragraph/3`, `Typography.Hyphen.hyphenate/3`,
  and the option-taking arities of `link` and `text_link`. The `:shaping` and
  `:kerning` options of the fallback text functions are documented for the
  first time.

- **Internal functions are hidden from the generated docs.** Thirty-nine
  functions called only from inside the library — the per-table font parsers,
  the CFF and OpenType helpers, `PDF.FontEmbed`, the `Tincture.PDF` state
  functions the `Tincture` module wraps, and `PDF.Serialize.export/1` — are now
  `@doc false`. They are still public and callable; code that uses them is
  unaffected.

- **`Layout.Table` no longer claims cells wrap.** A cell is drawn as one line
  of text and every row has the same height.

- **README and ROADMAP corrected against the code.** Transparency and
  gradients, implemented in 0.2.0, are no longer listed as missing or as open
  work. The examples list has nine scripts, including `remote_links.exs`. The
  ROADMAP's structure-type count was inverted and now reads 19 of 37
  exercised, and its PDF/UA-1 summary states that coverage. Its accessibility
  item lists only the PAC audit as remaining, and the `/CIDSet` note under
  PDF/A-1 states its reason rather than pointing at a note that did not exist.
  Test, coverage and Credo figures are re-measured.

- **macOS Preview does not follow links into another file.** Clicking one shows
  a permission alert and the target does not open (observed on macOS 26.6.2).
  Preview is the default PDF viewer on macOS, so the `link/7` docs, ROADMAP and
  `examples/README.md` now say so, alongside the browser-embedded viewers
  already listed, and that a desktop reader which follows cross-file links is
  needed.

### Infrastructure

- **Credo `--strict` passes again under the stricter structural thresholds.**
  The 70 findings already in `lib/` are exempted one by one with an inline
  comment naming the check, so the debt is a list rather than a relaxed
  threshold; new code is held to the full bar. `test/` and `scripts/` are
  exempt from the structural checks only.
- **veraPDF is pinned to 1.30.2 in CI.** The unversioned installer URL follows
  the latest release, so a veraPDF release could change what CI validates
  against with no change in this repository.
- **The corpus audit covers every document CI validates.** The two linked
  documents were validated in CI but not counted by
  `corpus_coverage_test.exs`. Neither emits a structure type the corpus
  lacked, so the coverage figures are unchanged.

## [0.3.2] — 2026-08-22

### Added

- **Links into another PDF file.** `{:file, path}` opens the target document,
  `{:file, path, page_number}` opens it at a page, on both `link/7` and
  `text_link/6`. This is a `/GoToR` action: `path` is a file specification
  resolved by the reader against the document that carries the link, so a set
  of documents that ship together can refer to each other and still resolve
  after being moved or zipped.

      Tincture.link(pdf, 72, 700, 200, 14,
        {:file, "Attached documents/Appendix-A.pdf", 3},
        contents: "Appendix A, page 3: calibration procedure"
      )

  Page numbers count from 1 everywhere, including into a remote file. The
  1-based to 0-based conversion happens once, at serialisation: page 13 writes
  `/D [12 /Fit]`. Confirmed in a viewer before the code was written — a
  hand-written `/D [12 /Fit]` opens the thirteenth page in SumatraPDF — because
  an off-by-one here lands in a document the author no longer controls,
  pointing at the wrong page rather than failing visibly.

  Everything checkable is checked when the link is created, since a file target
  resolves nothing and nothing downstream can catch a mistake. Absolute paths
  are refused, because they name a location on the machine that wrote the file.
  Non-ASCII paths are refused, because the string form cannot carry them
  portably. Backslashes become forward slashes, which is the one silent
  transformation and earns it: a path that works on the author's machine and
  fails on the reader's is the failure mode worth designing out.

  Two limitations, stated here because they decide whether the feature suits
  you. **The page number is a promise about a file Tincture never reads** —
  nothing checks it, and if the target gains a page near the front, every link
  into it is silently off by one. Named destinations would survive that; the
  `{:file, path, {:named, name}}` shape is reserved and not implemented, so it
  can land later as a pure addition. **Tincture also cannot detect a missing or
  renamed target**, and what a viewer does with a file specification that
  resolves to nothing has not been observed here.

  Viewer support is not universal. Desktop readers follow these links; browser-
  embedded viewers generally do not, refusing local-file navigation as policy.
  Measured while building this: SumatraPDF follows them, Microsoft Edge renders
  the link and does nothing on click, Firefox's viewer does not act on them.

- **`:new_window` on `link/7` and `text_link/6`.** A genuine tri-state: `true`
  and `false` both write `/NewWindow`, and omitting the option omits the key.
  That is a different instruction, not a shorthand for `false` — it leaves the
  choice to the reader's viewer instead of overriding a preference they may
  have set. With the key absent, SumatraPDF opened a new tab of its own accord.

- **A two-document example.** `examples/remote_links.exs` writes a report and a
  linked appendix beside it, the first example that produces more than one
  file. Both are tagged and both pass PDF/UA-1: a main document that is
  accessible and an appendix that is not makes a set half-readable, with no way
  for a reader to tell before opening it.

### Changed

- **`archival.pdf` carries a remote link.** ISO 19005-2 clause 6.5.1 lists the
  actions PDF/A permits and `GoToR` is on it — the rule is an allowlist,
  confirmed from veraPDF's own profile XML and then against real bytes. That
  only means something if a validated document actually contains one, so now
  one does. `PDF.Archival` gains no rule; the standard permits this.

- **CI validates the linked pair too.** Eight claims now rather than six.

## [0.3.1] — 2026-08-22

### Fixed

- **A `:note` carries an `/ID`, resolvable through `/IDTree`.** ISO 14289-1
  clause 7.9 requires a Note element to have an `/ID`, and requires it to be
  unique. Tincture wrote neither, so a tagged document containing a `:note`
  failed PDF/UA — measured with veraPDF 1.30.2 against 0.3.0, not inferred from
  the clause.

  The identifier is generated: sequential, zero-padded, derived from position
  in the structure tree, so output stays byte-reproducible. An `:id` option on
  `tag/4` overrides it for a caller who needs a stable external reference, and
  a collision raises rather than shipping a document that breaks test 2.

  Generating it is the right call here and the opposite of the `:contents`
  decision in 0.3.0, which is deliberate: `/Contents` is human-meaningful text
  a machine cannot invent, so auto-filling it would manufacture conformance
  while telling a screen-reader user nothing. An `/ID` carries no meaning.
  Requiring authors to invent unique strings would produce collisions and
  nothing else.

  `/StructTreeRoot` now also emits an `/IDTree`. ISO 32000-1 makes that name
  tree the mechanism by which an `/ID` is dereferenced, so an `/ID` without one
  is unusable rather than merely unverified — and no veraPDF profile carries a
  rule about the tree at all, so nothing would have reported it. Its `/Names`
  array is ordered by byte comparison, which a conforming consumer is entitled
  to binary-search; the identifiers are zero-padded so that lexical and
  numeric order agree past `note0009`.

  The tree is emitted only when something registers an identifier, so a
  document with no `:note` serialises exactly as it did under 0.3.0.

  `compliant.pdf` now carries a tagged note, so clause 7.9 is exercised on
  every release rather than passing for want of anything to match.

## [0.3.0] — 2026-08-22

### Added

- **`Layout.Box` and `Layout.Template` tag themselves.** `Layout.Table` already
  did; these were the two layout helpers that produced untagged content in a
  tagged document, which a reader announces as stray noise. Both take `:tag`,
  defaulting to `:auto` — marking up only when the caller is already tagging,
  since a structure tree holding one element and nothing else reads worse than
  none at all.

  `Layout.Box` also takes `:tag_as`, and the value that matters is `:artifact`.
  A watermark, a running strapline or a repeated sidebar label is text a reader
  should *skip*; marking it `/P` means it is read out on every page. Structure
  that is well-formed but wrong is exactly what a conformance checker cannot
  catch — veraPDF verifies the tree is valid, not that it describes the page.

  `Layout.Template` marks its header and footer as artifacts for the same
  reason: running furniture repeats on every page and says nothing about the
  content.

- **`/Tabs /S` on tagged pages.** Tab order now follows the structure tree
  rather than the order annotations happened to be added in, which is what a
  keyboard user gets as soon as a page carries both links and form fields.
  Untagged pages do not carry it — there is no structure to follow, and
  emitting it always would have rewritten every existing document for nothing.

- **veraPDF runs in CI, and its reports are uploaded.** Every conformance
  claim in the README rested on a validator that had never run in the pipeline
  — through 0.2.0 it was a manual step on whichever machine last had it
  installed. The examples job now installs veraPDF, validates the five claims
  the README makes, fails the build on any of them, and uploads the
  machine-readable reports as an artifact. A conformance claim a stranger
  cannot check is one they have to take on trust.

- **What the validated corpus actually exercises, written down.** veraPDF
  scores rules, not features, and a rule with nothing to match counts as
  passed — which is how tagged links scored 106 of 106 for two releases while
  being unreachable from the structure tree.

  The README now lists it: of the 37 structure types Tincture can emit, the
  validated documents emit 18. The other 19 have never been through a
  validator. Two of those are known broken rather than merely unexercised —
  `:note` fails clause 7.9 for want of an `/ID` (fixed in 0.3.1), and form
  fields cannot be made conformant at all, since clause 7.18.4 wants a widget
  nested in a `Form` element and Tincture has no such tag.

  A test pins the set, so it fails when a type becomes covered and when a new
  uncovered one arrives. The list is meant to shrink.

- **`:contents` on `link/7` and `text_link/6`,** the link's alternate
  description. A link's rectangle describes nothing on its own, so a reader
  that reaches the annotation has only `/Contents` to announce. Say where the
  link goes — `"ISO 14289-1 at iso.org"`, not `"link"`.

  It is required in a tagged document and there is no default, deliberately.
  The obvious convenience would be to reuse `text_link`'s visible text, and
  most call sites would become conformant for free — but a description that
  mechanically repeats the link text satisfies the validator while telling a
  screen reader user nothing, and `"click here"` is exactly where that does
  harm. Generating it would be manufacturing conformance.

  `text_link/6` accepts `contents: :text` where the text genuinely is the
  description. Still a deliberate act, just a short one.

- **`Tincture.pdf_ua_violations/1`.** Tagging is a claim: the catalog carries
  `/MarkInfo` and the XMP carries `pdfuaid:part`, and a reader that finds
  structure trusts it. This lists every PDF/UA violation Tincture can detect,
  without exporting — a `:figure` with no alternative text, a link annotation
  outside the structure tree, a link nested in an element other than `:link`.
  See `Tincture.PDF.Accessibility`.

  Only what is structural and therefore visible to a library. Whether an
  alternative text is *accurate*, or whether a reading order matches intent, is
  not something this can settle for you.

### Changed

- **`export/2` refuses a tagged document that breaks a PDF/UA rule Tincture can
  see.** The same treatment a false PDF/A claim already got: it raises, naming
  each violation and its clause, and `enforce: false` exports anyway with a
  warning.

  Three rules are checked, and all three previously wrote without complaint, so
  a document that exported under 0.2.0 may now raise:

  - a `:figure` with no alternative text. The reader announces an element it
    cannot describe, and the person using it learns only that something is
    there — worse than leaving the document untagged;
  - a link annotation outside the structure tree, or nested in an element
    other than `:link`;
  - a link annotation with no alternate description in `/Contents`.

  Wrap links in `tag(:link, ...)` and give them `contents:`, pass `alt:` to a
  `:figure`, or pass `enforce: false` to export regardless.

- **A tagged link annotation is written as an indirect object.** It used to be
  a dictionary inline in the page's `/Annots` array, which has no object number
  for `/OBJR` to name. Object numbering therefore shifts in any tagged document
  that contains a link — relevant only if you diff, checksum or byte-pin your
  output.

  An untagged link is still written inline, deliberately: a fix for tagged
  documents should not renumber objects for people it does not apply to.
  Untagged output is unchanged byte for byte, confirmed across all eight
  examples.

- **The examples embed a vendored font, so their output is reproducible.**
  An embedded font goes into the file byte for byte, so the committed PDFs
  under `examples/output/` depended on which fonts the generating machine had:
  running `mix examples` anywhere else rewrote all of them without a single
  source change, and the committed output could only be reproduced by whoever
  produced it.

  `examples/fonts/` now carries Liberation Serif and Liberation Sans 2.1.4,
  under the SIL Open Font License 1.1 — verified from each font's own `name`
  table, not taken on trust. Output is now identical on every machine, so a
  diff there means something changed. `signed.pdf` still differs on every run,
  because a signature carries the signing time.

  These are **not** in the Hex package: `files:` in `mix.exs` excludes
  `examples/` entirely, and Tincture still ships no font programs. Nothing here
  constrains what you embed in your own documents.

### Fixed

- **A `/Link` structure element now references its annotation.** Three things
  PDF/UA-1 requires, and that no tagged document Tincture has written — 0.1.0
  and 0.2.0 included — had:

  - the `/Link` element's `/K` now holds `<< /Type /OBJR /Obj n 0 R >>`, naming
    the annotation as a child of the element;
  - the link annotation now carries `/StructParent`;
  - `/ParentTree` now resolves both directions — an annotation key to its
    structure element, a page key to its array of marked-content parents.

  `/StructParent` and a page's `/StructParents` index the same number tree, so
  the keys come from one counter: pages take `0..n-1`, annotations continue
  from `n`. A link created inside `tag(:link, ...)` is associated
  automatically, so no call site changes.

  Measured against veraPDF 1.30.2, a tagged link failed three machine rules
  before this release — ISO 14289-1 clause 7.18.1 test 2, clause 7.18.5 test 1
  and clause 7.18.5 test 2. Structure references clear 7.18.5 test 1;
  `:contents` clears the other two. A tagged link now passes `--flavour ua1`.

  Worth knowing how this survived two releases. veraPDF checks all three, and
  always did. They never fired because `compliant.pdf` — the example behind the
  106/106 figure — contained no link annotations at all, and a rule with
  nothing to match counts as passed. The gap was in the validated corpus, not
  in the validator. `compliant.pdf` now carries a tagged link, so those three
  rules are exercised on every release.

## [0.2.0] — 2026-07-31

### Added

- **Transparency and shading.** `Tincture.set_alpha/2` sets constant alpha for
  fill and stroke; `Tincture.linear_gradient/7` and
  `Tincture.radial_gradient/7` fill a rectangle with an axial or radial
  gradient. Two stops interpolate directly, more are stitched, so a multi-stop
  gradient costs nothing extra to ask for.

  Until now the drawing API could not vary a colour across a region or draw
  anything at less than full opacity — PNG alpha arrived through `/SMask` on an
  image, and nothing else. A design-led document, which is to say a cover or a
  marketing page, wanted both.

  A gradient is paint rather than a shape: it ignores the current fill colour,
  and it clips to its own rectangle and restores the graphics state, so it
  cannot leave a clip behind. Alpha *is* state and applies until restored,
  which is the one thing worth remembering about it.

  Both `/ExtGState` and `/Shading` are written inline into the page's resource
  dictionary. Neither carries a stream, so neither needs an object number, and
  not allocating one means a document that uses no gradient is byte-for-byte
  what it was before — every existing fixture lock still passes untouched.

  See [`examples/gradient.exs`](https://github.com/thatsme/tincture/blob/main/examples/gradient.exs).

### Fixed

- **Standard font metrics parsed to nothing on a CRLF checkout.** The base-14
  width and kerning tables are read out of `priv/standard_fonts/eg_font_*.erl`
  with regexes anchored `;$` under `/m`, and Erlang's `:re` treats LF alone as a
  line ending — so a `\r` before every newline matched no width line at all.
  Every one of the fourteen fonts then loaded an empty table, every string
  measured 0.0 wide, and 44 tests failed in justification, line breaking, box
  fitting and the PDF fixture hashes, none of them anywhere near the cause.

  Git for Windows sets `core.autocrlf=true` by default and the repository
  shipped no `.gitattributes`, so this hit any Windows clone. CI runs on Linux
  and never saw it. The published package is unaffected — its tarball carries
  LF — so this cost contributors rather than users.

  Three changes, because one was not enough: `.gitattributes` pins the tree to
  LF so the conversion cannot happen; the regexes accept an optional `\r` so a
  mangled checkout still parses; and an empty width table now raises where it
  previously returned silently, since a shipped metric file always declares
  widths. A parse failure names itself now instead of surfacing as arithmetic.

- **Examples crashed on a machine with no font installed.** `Examples.Fonts`
  returns `{pdf, embedded?}` and resolves a name to a standard font when nothing
  could be embedded, but `invoice.exs` and `form.exs` discarded that flag and
  then drew with `"Body"` — a name the document does not know unless
  registration succeeded. Both raised `unknown font: Body`.

  Not a Windows problem, though that is where it showed: the candidate list held
  only macOS and Linux paths, so Windows always took the no-font branch. A slim
  container takes it too — most base images install no fonts — so this equally
  broke `elixir:*-slim` and minimal CI runners. Windows font candidates are now
  included, derived from `WINDIR` rather than assuming `C:`.

  `archival.exs` failed differently and for a real reason: PDF/A forbids
  unembedded fonts, so with no font available the document breaks the claim it
  carries and `export/2` correctly refuses it. It said it would still produce
  the document, which stopped being true when that enforcement was added. It now
  exports with `enforce: false`, which is what the option is for.

  CI never ran `mix examples`, which is why none of this was caught. It does
  now, both with a font present and with the helper forced to find none.

## [0.1.0] — 2026-07-26

First release under the Tincture name.

Tincture is a fork of [ex_guten](https://github.com/hwatkins/ex_guten) by Hugh
Watkins (MIT), which is itself an Elixir port of Joe Armstrong's Erlang
[erlguten](https://github.com/CarlWright/NGerlguten). Most of the engine — the
TrueType/OpenType parser, the Knuth-Plass line breaker, the TeX hyphenation
port, the PDF object serialiser — is his work, carried forward here. See
[NOTICE](NOTICE) for the full attribution chain.

`0.1.0` rather than a higher number is deliberate. The engine is mature, but
the public API under this name is new and may still move before 1.0.

### Added

- **Tagged PDF, for accessibility.** `Tincture.tag/4` and
  `Tincture.set_language/2` produce logical structure: a `/StructTreeRoot`,
  marked content bracketing the operators that draw each element, a parent tree
  linking the two, `/MarkInfo`, `/Lang`, alternative text, and `/Scope` on table
  header cells. An untagged PDF is a picture of a document — nothing records
  which glyphs are a heading or what order to read them in — so this is the
  layer assistive technology actually reads.

  This produces the structure; it does not *certify* PDF/UA. Conformance is a
  validation exercise against a checker such as veraPDF or PAC, which enforces
  further rules a library cannot check on your behalf.
- **Verified PDF/UA-1 conformance.** `examples/output/accessible.pdf` passes
  veraPDF 1.30.2 against the PDF/UA-1 profile: 106 of 106 rules, 1701 of 1701
  checks. Validating it found three real defects, all fixed below.
- **PDF/A, verified.** `Tincture.set_pdf_a/2` produces archival output:
  `examples/output/archival.pdf` passes veraPDF 1.30.2 at PDF/A-2b, 2u and
  **2a**, and PDF/UA-1 simultaneously. Adds an sRGB output intent, XMP carrying
  the conformance claim, and a file identifier.
- **`Tincture.export/2` refuses a false PDF/A claim.** `set_pdf_a/2` writes a
  conformance assertion into the file, so a document that declares a level and
  breaks it lies about itself — and nothing discovers that until someone relies
  on it. Export now raises, naming every violation and the clause it breaks.
  `Tincture.pdf_a_violations/1` returns the list without exporting, and
  `export(pdf, enforce: false)` exports anyway, logging what it let through.

  Every rule was confirmed against veraPDF rather than read off a
  specification. Refused: unembedded fonts, encryption, text and choice fields,
  signature fields, push buttons, and level A without tagging. Allowed:
  checkboxes, radio buttons and links, all verified compliant.

  This is not a conformance check and does not claim to be — Tincture sees the
  document it built, not the file a validator sees.
- **Digital signatures** (first shipped in 0.2.0; listed here in error until
  0.3.5). `Tincture.sign/3` produces a detached PKCS#7 signature covering the
  whole file, verified against OpenSSL rather than only against itself.
  `Tincture.PDF.CMS` builds the CMS `SignedData` structure in DER, since OTP
  ships no encoder for it; `:crypto` and `:public_key` are OTP applications,
  so there are still no third-party dependencies.

  Signing is the one thing in Tincture that is not a pure transformation: a
  signature covers the finished bytes, so `export/2` reserves space, measures
  the real offsets, signs, and patches the result back without moving anything.

  No timestamp authority yet, so a signature proves the document has not
  changed — not when it was signed.
- **`Tincture.PDF.ICC`** — a built-in sRGB ICC profile, generated from the
  published constants rather than read from the system or shipped from
  elsewhere, so archival output is reproducible on any machine. Uses the real
  sRGB tone curve including its linear segment, not the gamma 2.2 shortcut.
- **A file identifier on every document.** `/ID` was emitted only for encrypted
  documents; PDF/A requires one always. Derived from the content rather than the
  clock, so building the same document twice produces identical bytes and an
  archived file can be checked against a rebuild.
- **XMP metadata.** The catalog now carries a `/Metadata` stream — Dublin Core
  title, creator and description, plus `pdfuaid:part` for a tagged document.
  The info dictionary alone satisfies neither PDF/UA nor PDF/A.
- **`/ViewerPreferences << /DisplayDocTitle true >>`** on tagged documents, so a
  reader shows the document's title rather than its file name.
- **`Tincture.Layout.Table.render/6` tags itself.** Inside a tagged document it
  emits `/Table`, `/THead`, `/TBody`, `/TR` and a `/TH` or `/TD` per cell, gives
  header cells a `/Scope`, and marks its own borders as artifacts. It could not
  be tagged by hand, because it draws the whole grid in one call. Controlled by
  `:tag`, which defaults to `:auto` — tagging only when the caller is already
  tagging, since a structure tree containing nothing but a table reads worse
  than none at all.
- **`Tincture.artifact/2`**, marking decoration — rules, borders, page furniture
  — as content to skip. In a tagged document every operator must be either
  tagged or an artifact; anything that is neither is announced as stray noise.
- **Telemetry.** Three spans — `[:tincture, :export]`, `[:tincture, :page]` and
  `[:tincture, :font, :embed]` — covering document duration and size, per-page
  timing, and per-font embedding with source and embedded sizes so subsetting is
  measurable. `:telemetry` is an **optional** dependency: without it every event
  call compiles away, so Tincture still has no required runtime dependencies.
  See `Tincture.Telemetry`.
- **Hyperlinks and annotations** — external URLs and internal page targets, via
  `Tincture.link/6` and `Tincture.text_link/5`. Previously the library emitted
  no `/Annot` objects at all.
- **Interactive forms (AcroForm)** — text fields, checkboxes and choice fields,
  via `Tincture.text_field/7`, `Tincture.checkbox/6` and
  `Tincture.choice_field/7`. Supports field flags (multiline, password,
  read-only, required, dropdown, editable, sort), maximum length, tooltips and
  initial values.
- **The remaining form field types.** `Tincture.radio_group/4`,
  `Tincture.push_button/7` and `Tincture.signature_field/7` complete the field
  set. A radio group is the first field that is not a single object: the
  specification models it as a parent field holding the value with a kid widget
  per button, so the serialiser now emits multi-object fields.
- **Generated appearance streams for button-like fields.** Radio buttons,
  checkboxes and push buttons now carry real `/AP` streams. Previously they
  relied entirely on `/NeedAppearances`, which only *interactive* viewers
  honour — so a checkbox was invisible when printed, thumbnailed or rasterised
  server-side, and a push button, whose face is nothing but appearance, showed
  nothing at all. A radio button additionally cannot work without one, since
  its export value *is* the name of its "on" appearance state.
- **AES-256 encryption** — `Tincture.encrypt/2`, standard security handler
  revision 6 (`/V 5 /R 6`, PDF 2.0). User and owner passwords, permission
  flags, optional metadata encryption. Note that an owner password alone is
  advisory: the document is then encrypted under the empty user password and
  any reader can open it. Only a user password is real protection.
- `Tincture.Font.Context` — a measurement context pairing a document's embedded
  metrics with the static ones, so anything holding a document can measure any
  font that document can draw. The document-aware entry points build one
  themselves, so laying out an embedded font now needs nothing extra:

      Tincture.text_paragraph(pdf, 50, 700,
        RichText.from_plain(terms, font: "Body", size: 10), 400, align: :justified)

- `RichText.remeasure/2` and a `:context` option on `RichText.from_plain/2` and
  `from_runs/2`, for laying text out through `Tincture.Typography` directly.
- `RichText.unmeasured_fonts/1`, reporting which fonts are still estimates.
- `Tincture.Font.UnicodeRanges` — the complete OpenType `OS/2 ulUnicodeRange`
  bit table.
- **Showcase documents.** Five reference documents built with the public API,
  each with an end-to-end test and a render script under `scripts/`: an invoice,
  a bank statement, a Markdown-sourced document, a marketing poster and a
  multi-font report. Invoice and bank statement additionally carry locked
  SHA-256 fixtures; the other three are tested but not byte-locked.
- **`examples/`**, with the produced PDFs committed. An invoice, an interactive
  form exercising every field type, and a telemetry report. `mix examples` runs
  them all. Font paths are resolved per platform.
- **`examples/compliant.exs`**, a PDF/UA template with every requirement
  annotated where it is satisfied — including list structure — validated at
  106 of 106 rules and 2605 of 2605 checks.
- `mix check`, which runs every gate CI runs, in the same order.

### Changed

- **Font subsetting is now on by default** (`subset: :used_text`). Only the
  glyphs a document draws are embedded, which typically cuts an embedded font
  by 70–90%. Previously it defaulted to `:none` and was undocumented. Pass
  `subset: :none` for the old behaviour.
- **Link annotations omitted `/F`.** Every annotation needs one, and a link
  without it is a link that vanishes when the page is printed. Failed ISO
  19005-2 clause 6.3.2, which made external links impossible in an archival
  document. Now `/F 4` (Print), and links are PDF/A-valid.
- **`/NeedAppearances` was set whenever a document had any form field**, even
  ones that carry their own appearance streams. Only text and choice fields
  need it — a checkbox or radio button draws every state itself. It is now
  emitted only when something actually requires it, which makes checkbox and
  radio-button forms valid PDF/A where they previously were not.
- **Stream `/Length` was overstated by one byte** on content streams, form
  XObjects and CMaps. The EOL before `endstream` is a delimiter rather than
  stream data, so a stream whose own last byte is a newline needs one of each —
  otherwise its final byte is consumed as the delimiter. Every content stream
  ends in a newline, so every one was affected. Failed ISO 19005-2 clause
  6.1.7.1; found by validation.
- **`/CIDSet` is no longer emitted.** It must identify exactly the CIDs present
  in the embedded program, and subsetting falls back to the whole font on
  several paths while the name keeps its subset tag — so an accurate one cannot
  be produced at that point. veraPDF rejects an inaccurate CIDSet (ISO 14289-1
  clause 7.21.4.2) where an absent one is conformant; it is optional in PDF 1.7
  and deprecated in PDF 2.0. Required only for PDF/A-1, which is not yet a
  target.
- **Table `/Scope` moved into an attribute dictionary.** It was emitted as a
  direct key on the structure element, where a reader ignores it — leaving the
  table's structure undeterminable and failing ISO 14289-1 clause 7.5. It now
  reads `/A << /O /Table /Scope /Column >>`. Found by validation.
- **Form fields now reject a non-standard font.** A field's value is rendered
  by the viewer from its `/DA` string, which resolves against the AcroForm
  resource dictionary — and that can only carry the standard 14. Naming an
  embedded font there emitted a font dictionary no viewer could resolve, so the
  value silently did not render. Static text is unaffected.
- **Rich text no longer raises on an unknown font at construction.** It cannot:
  an embedded font is unresolvable until a document is known, and at that point
  indistinguishable from a typo. Tokens whose font could not be resolved carry
  an estimated width and `measured?: false`, and `Typography.layout_paragraph/3`
  refuses to lay those out — so a mistyped font name still fails loudly, with a
  better message, at the point where the answer is actually knowable rather
  than silently producing a plausible-looking but wrong paragraph.
- Decomposed the two modules that held most of the library. `Font.TTF` went
  from 4,530 lines with a single public function to a coordinator delegating to
  `TTF.Cmap`, `TTF.Glyf`, `TTF.Name`, `OpenType.GPOS`, `OpenType.GSUB`,
  `OpenType.Common`, `Font.CFF` and `Font.Binary`. `PDF.Serialize` went from
  3,491 lines to 516, with font embedding extracted to `PDF.FontEmbed` and PDF
  syntax primitives to `PDF.Object`.
- Documentation. The layout and typography API — 15 public functions across
  five modules — was `@moduledoc false` and invisible in generated docs.

### Fixed

- **Embedded fonts could not be laid out.** Font embedding and the typography
  engine — the library's two headline features — did not compose. Every layout
  entry point measured through `Font.text_width/3`, which resolves only the
  standard 14 fonts and AFM files on disk. An embedded TrueType font has no
  AFM; its metrics are parsed at registration and live on the document, so a
  pure function could never see them. `text_paragraph/6`, `Layout.Box.flow_text/7`,
  `Layout.Table.render/6` with `:auto` columns and `text_link/6` all raised
  `unknown font` for any embedded font. The metrics were parsed, correct, and
  sitting unused: the drawing path had its own private copy of the measurement
  code all along.
- **Subsetting silently fell back to embedding the whole font** for any text
  containing a space. A glyph with no outline is encoded as zero bytes, which
  the subsetter treated as malformed, aborting the subset. Since almost every
  string contains a space, subsetting was effectively never applied.
- **A malformed `name` table crashed the parse.** `:unicode.characters_to_binary/3`
  signals bad input by returning a tuple rather than raising, so a rescue never
  fired and the tuple reached a function expecting a binary. A truncated
  UTF-16BE font name — what a bad subsetter produces — raised
  `FunctionClauseError` instead of being skipped.
- **The `OS/2` Unicode range table was 91% missing.** Only 11 of ~123
  `ulUnicodeRange` bits were mapped, all below 32, so `div(bit, 32)` was always
  0 and the font's `ulUnicodeRange2/3/4` words were parsed and then ignored.
  Any CJK, Hangul, punctuation, currency or math codepoint was reported as
  unsupported.
- `Typography.Hyphen` called `File.stream!/3` with the argument order deprecated
  in Elixir 1.16 — on the `:en_gb` path, the default locale.
- The `t:Tincture.rich_text/0` type was declared as a plain map while every caller requires a
  `%RichText{}` struct.
- A divide-by-zero in `Benchmark.Document` when `:timer.tc` reports 0µs on a
  fast machine.

### Infrastructure

- CI now passes. Upstream's 13 workflow runs all failed at
  `mix format --check-formatted`, so its test suite had never executed in CI.
  Tincture runs format, warnings-as-errors, Credo, Dialyzer and coverage,
  with the test suite on Elixir 1.16, 1.17, 1.18 and 1.19.
- 1,011 tests, up from 444 (one of which failed).
- Coverage measured and gated at 80%; currently 88.3%.
- Credo at `--strict` with zero issues, down from 174.
- Dialyzer passing, with a documented ignore file for defensive clauses that
  keep functions total.

[Unreleased]: https://github.com/thatsme/tincture/compare/v0.5.13...HEAD
[0.5.13]: https://github.com/thatsme/tincture/compare/v0.5.12...v0.5.13
[0.5.12]: https://github.com/thatsme/tincture/compare/v0.5.11...v0.5.12
[0.5.11]: https://github.com/thatsme/tincture/compare/v0.5.10...v0.5.11
[0.5.10]: https://github.com/thatsme/tincture/compare/v0.5.9...v0.5.10
[0.5.9]: https://github.com/thatsme/tincture/compare/v0.5.8...v0.5.9
[0.5.8]: https://github.com/thatsme/tincture/compare/v0.5.7...v0.5.8
[0.5.7]: https://github.com/thatsme/tincture/compare/v0.5.6...v0.5.7
[0.5.6]: https://github.com/thatsme/tincture/compare/v0.5.5...v0.5.6
[0.5.5]: https://github.com/thatsme/tincture/compare/v0.5.4...v0.5.5
[0.5.4]: https://github.com/thatsme/tincture/compare/v0.5.3...v0.5.4
[0.5.3]: https://github.com/thatsme/tincture/compare/v0.5.2...v0.5.3
[0.5.2]: https://github.com/thatsme/tincture/compare/v0.5.1...v0.5.2
[0.5.1]: https://github.com/thatsme/tincture/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/thatsme/tincture/compare/v0.4.2...v0.5.0
[0.4.2]: https://github.com/thatsme/tincture/compare/v0.4.1...v0.4.2
[0.4.1]: https://github.com/thatsme/tincture/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/thatsme/tincture/compare/v0.3.13...v0.4.0
[0.3.13]: https://github.com/thatsme/tincture/compare/v0.3.12...v0.3.13
[0.3.12]: https://github.com/thatsme/tincture/compare/v0.3.11...v0.3.12
[0.3.11]: https://github.com/thatsme/tincture/compare/v0.3.10...v0.3.11
[0.3.10]: https://github.com/thatsme/tincture/compare/v0.3.9...v0.3.10
[0.3.9]: https://github.com/thatsme/tincture/compare/v0.3.8...v0.3.9
[0.3.8]: https://github.com/thatsme/tincture/compare/v0.3.7...v0.3.8
[0.3.7]: https://github.com/thatsme/tincture/compare/v0.3.6...v0.3.7
[0.3.6]: https://github.com/thatsme/tincture/compare/v0.3.5...v0.3.6
[0.3.5]: https://github.com/thatsme/tincture/compare/v0.3.4...v0.3.5
[0.3.4]: https://github.com/thatsme/tincture/compare/v0.3.3...v0.3.4
[0.3.3]: https://github.com/thatsme/tincture/compare/v0.3.2...v0.3.3
[0.3.2]: https://github.com/thatsme/tincture/compare/v0.3.1...v0.3.2
[0.3.1]: https://github.com/thatsme/tincture/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/thatsme/tincture/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/thatsme/tincture/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/thatsme/tincture/releases/tag/v0.1.0
