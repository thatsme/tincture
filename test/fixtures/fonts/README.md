# Test fonts

Small subsets of three open fonts, for the unit tests and for
`scripts/glyph_check.py`, which draws documents made with them. They are test
data: the Hex package does not contain them.

| File | Made from | What it is for |
|---|---|---|
| `name_keyed.otf` | Source Serif 4 | CFF outlines, glyphs found by name |
| `name_keyed_2048.otf` | the file above | 2048 units per em, and no `FontMatrix` in the CFF |
| `composite.otf` | the first file | "é" built from "e" and "´" by `endchar` |
| `cid_keyed.otf` | Noto Sans JP | CFF outlines, glyphs found by CID; variation selectors |
| `cid_keyed_2048.otf` | the file above | 2048 units per em, and no `FontMatrix` in the CFF |
| `truetype.ttf` | Shippori Mincho | TrueType outlines |
| `sequences.otf` | Noto Sans JP | variants of a character, each also mapped from U+E000 to U+E003; a bounding box much taller than a line |
| `sequences.ttf` | the file above | the same with TrueType outlines |

`cid_keyed.otf` and `truetype.ttf` have characters above U+FFFF, two of which
share their first UTF-16 unit (U+20BB7 and U+20B9F), and two characters that
share a glyph (U+6AF8 and U+237F1).

## Licences

All three fonts are under the SIL Open Font License 1.1, and so are these
subsets. The licences are beside them: `LICENSE-source-serif.md`,
`LICENSE-noto-sans-jp.txt` and `LICENSE-shippori-mincho.txt`. The subsets are
renamed, because Source Serif reserves the font name "Source".

## Making them again

`make.py` needs Python and fontTools 4.60.1, and checks the SHA-256 of each
source. The same sources give the same bytes.

    mkdir -p tmp/fonts && cd tmp/fonts
    curl -LO https://raw.githubusercontent.com/adobe-fonts/source-serif/release/OTF/SourceSerif4-Regular.otf
    curl -LO https://raw.githubusercontent.com/notofonts/noto-cjk/main/Sans/SubsetOTF/JP/NotoSansJP-Regular.otf
    curl -LO https://raw.githubusercontent.com/google/fonts/main/ofl/shipporimincho/ShipporiMincho-Regular.ttf
    cd ../..
    pip install fonttools==4.60.1
    python test/fixtures/fonts/make.py tmp/fonts
