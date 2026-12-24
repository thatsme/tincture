# Hyphenated paragraphs

Status: **proposed**. No code yet.

## What is missing

A line ends at a space, or after a word written with a hyphen at its end. In a
narrow column that leaves ragged edges, or wide spaces in justified text, and a
word wider than the column runs over its edge. `Typography.Hyphen` knows where
words may be broken, and paragraph layout does not use it.

## The option

    Typography.layout_paragraph(rich, 220, hyphenate: :en_gb)

| Option | Values | Default |
|---|---|---|
| `:hyphenate` | `false`, or a language of `Typography.Hyphen` | `false` |
| `:hyphen_left_min` | fewest letters before a break | `2` |
| `:hyphen_right_min` | fewest letters after a break | `3` |

They are layout options, so `Tincture.text_paragraph/6`, `Layout.Box` and
`Layout.Template` take them too. An unsupported language raises, also when no
word needs breaking.

Without `:hyphenate`, the output is the same to the byte.

## Which words are broken

- A word is broken where `Typography.Hyphen` allows it, and after a hyphen of
  its own ("well-known"), where no second hyphen is added.
- Words with a digit, web addresses, e-mail addresses and file names stay whole.
- A word in several styles is hyphenated as the one word it is. The hyphen takes
  the style of the letter before it.
- A word wider than its line is broken at the same places. If it has none, or a
  part is still too wide, it runs over the edge as it does today. Nothing is
  broken at a place that the language does not allow.

A part is measured as it is drawn, with its hyphen, so kerning is right. A word
that is not broken stays one token and is drawn as before.

## How often

A prototype broke 60 paragraphs of this project's documentation (4,206 words,
Times-Roman 11, left aligned). "Gap" is the mean empty part of a line; "runs" is
the number of places where more than two lines in a row end in a hyphen.

| Width | Way of breaking | Hyphenated lines | Gap | Runs |
|---|---|---|---|---|
| 140 pt | greedy, no hyphenation | 0% | 12.5% | 0 |
| | greedy | 19.4% | 9.3% | 5 |
| | optimal, no penalties | 26.0% | 9.0% | 11 |
| | optimal, penalties of 1% and 3% | 15.6% | 9.5% | 0 |
| 220 pt | greedy, no hyphenation | 0% | 8.0% | 0 |
| | greedy | 17.2% | 6.0% | 2 |
| | optimal, no penalties | 22.4% | 5.9% | 6 |
| | optimal, penalties of 1% and 3% | 9.4% | 6.4% | 0 |
| 450 pt | greedy, no hyphenation | 0% | 4.2% | 0 |
| | greedy | 19.0% | 3.0% | 0 |
| | optimal, no penalties | 21.3% | 3.0% | 0 |
| | optimal, penalties of 1% and 3% | 2.3% | 3.7% | 0 |

- **`:greedy`** breaks a word whenever a part of it fits.
- **`:optimal`**, with `:hyphenate`, gets defaults other than `0`:
  `:hyphen_penalty` is 1% of the square of the line's width, and
  `:consecutive_hyphen_penalty` 3%. No runs are left. Compared with no
  penalties, narrow columns keep most of the gain, where it is needed: 86% of it
  at 140 pt and 76% at 220 pt. At 450 pt 42% is left, with a ninth of the
  hyphens. A value given by the caller is used as it is.

**Justified text depends on a defect that has to be corrected first.** With
`line_break: :optimal`, `align: :justified` and the default
`justify_max_space_multiplier: :infinity`, every line that can be stretched costs
nothing. The breaker then has nothing to compare, and chooses the lines that
`:greedy` does: in 60 of the same 60 paragraphs at 220 pt and at 450 pt, and in
58 at 140 pt. With any penalty for a hyphen it would never hyphenate. The
defaults for justified text are to be measured once a stretched line has a cost.

## What the hyphen is in the file

ISO 32000-1, 14.8.2.2.3, says that in a tagged PDF the hyphen of a word divided
at the end of a line shall be a soft hyphen, U+00AD, and that the producer shall
distinguish it from a hard one, U+002D. 14.9.4 gives the means: marked content
with a replacement text.

- **In a tagged document** an added hyphen is drawn in a `/Span` with
  `/ActualText` U+00AD, inside the element of its paragraph. A hyphen that the
  text itself has stays U+002D.
- **In any other document** it is a plain hyphen. Programs that extract text
  handle that best:

| Program | Plain hyphen | `/ActualText` U+00AD |
|---|---|---|
| PDFium | joined | joined |
| Poppler | joined | not joined, U+00AD kept |
| MuPDF, asked to join | joined | joined |
| MuPDF, pdf.js, pypdf, pdfminer.six | not joined | not joined |

**No veraPDF rule checks this.** None of the profiles in veraPDF names the soft
hyphen, so a document with the wrong hyphen passes. The only rule that applies
to such a `/Span` is that the language of its replacement text is known.
Therefore a check of the project's own reads the examples back and compares every
line-end hyphen with the text that was given, and an example document with
hyphenated, tagged text goes through veraPDF.

## From box to box

What does not fit in a box continues in the next one line by line, and each line
is read again as text. A divided word needs three things there:

- its hyphen stays an added one, and does not turn into a hyphen of the text;
- the rest of a word is not hyphenated as if it were a word, since patterns
  depend on where a word begins: it keeps the places found for the whole word;
- `spill_text`, which callers may lay out themselves, has divided words put
  together again, on the line where they begin. If a drawn line ends inside a
  word, it starts with the rest of that word.

`Line.text` is the line as it is drawn, with the hyphen.

## What does not change

- The languages: `:en_gb`, `:da_dk`, `:fi_fi`, `:nb_no` and `:sv_se`. Others need
  pattern files with a suitable licence, which is work of its own.
- Spelling. In Swedish and Norwegian a compound that drops one of three equal
  consonants takes it back when it is divided there: "busstopp" is "buss-" and
  "stopp". No letter is added. The patterns leave this word whole; whether
  they divide others like it is to be measured, and the documentation of the
  option says what was found.
- Text in table cells and form fields, which does not go through paragraph
  layout.

## Tests

- Without `:hyphenate`, the recorded layouts and every example are equal to the
  byte.
- With it, for generated text in every language, both ways of breaking lines and
  every entry point: the lines, with added hyphens removed, give back the text;
  every break is one that `Typography.Hyphen` gives for the whole word; no line is
  wider than the column unless a part of a word is.
- The same text in one style and in many breaks at the same places.
- Boxes of equal and of different widths, and pages.
- A tagged example, checked by veraPDF and by the check described above.
- The time for long text, against the measurements of 0.5.3.
