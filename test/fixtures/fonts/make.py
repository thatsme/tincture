"""Makes the fonts in this directory from the published ones. README.md says
which those are and how to run this.

    python test/fixtures/fonts/make.py SOURCE_DIR
"""
import hashlib
import sys
from pathlib import Path

from fontTools import subset
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont, newTable
from fontTools.ttLib.scaleUpem import scale_upem

HERE = Path(__file__).parent
SOURCE = Path(sys.argv[1])
ASCII = "".join(map(chr, range(0x20, 0x7F)))
CJK = "日本野家る葛飾\u6af8\U000237f1\U00020bb7\U00020b9f\u02bb\u2018é"
SELECTORS = "\U000e0100"

# Characters with a glyph of their own when a selector follows, and the
# private-use character that names the same glyph in the font made here, so
# that a program that knows nothing of selectors can draw it.
SEQUENCES = {
    (0x845B, 0xE0100): 0xE000,
    (0x3402, 0xE0101): 0xE001,
    (0x3402, 0xE0102): 0xE002,
    (0x8FBB, 0xE0100): 0xE003,
}

SOURCES = {
    "SourceSerif4-Regular.otf": "edf160d0d584deee8a3bb2c3371b2a7624ca63580fbe02c57c1f4c91e84d8787",
    "NotoSansJP-Regular.otf": "dff723ba59d57d136764a04b9b2d03205544f7cd785a711442d6d2d085ac5073",
    "ShipporiMincho-Regular.ttf": "769b5269f0f9bc6534b352c0e6bd856a566e03ff788f107191c2d835863570b2",
}


def source(name):
    data = (SOURCE / name).read_bytes()
    assert hashlib.sha256(data).hexdigest() == SOURCES[name], f"{name} is another version"
    return TTFont(SOURCE / name, recalcTimestamp=False)


def rename(font, name):
    """Copyright and licence stay; every name of the font itself changes."""
    postscript = name.replace(" ", "")
    names = {1: name, 2: "Regular", 3: postscript, 4: name, 6: postscript}
    kept = [r for r in font["name"].names if r.nameID in (0, 13, 14) and r.platformID == 3]
    font["name"].names = kept
    for name_id, text in names.items():
        font["name"].setName(text, name_id, 3, 1, 0x409)
    if "CFF " in font:
        cff = font["CFF "].cff
        cff.fontNames = [postscript]
        cff[0].FullName, cff[0].FamilyName = name, name
        if hasattr(cff[0], "FDArray"):
            for number, font_dict in enumerate(cff[0].FDArray):
                font_dict.FontName = f"{postscript}-{number}"


def cut(font, text, name, hinting=True):
    options = subset.Options()
    options.layout_features = []
    options.notdef_outline = True
    options.glyph_names = True
    options.hinting = hinting
    options.name_IDs = [0, 13, 14]
    cutter = subset.Subsetter(options)
    cutter.populate(text=text)
    cutter.subset(font)
    rename(font, name)
    return font


def save(font, name):
    font.save(HERE / name)
    print(name, (HERE / name).stat().st_size)


def reload(name):
    return TTFont(HERE / name, recalcTimestamp=False)


def scaled(name, out, family):
    font = reload(name)
    scale_upem(font, 2048)
    # OpenType states the scale in head, and a CFF may leave it out.
    top = font["CFF "].cff[0]
    for each in [top, *getattr(top, "FDArray", [])]:
        each.rawDict.pop("FontMatrix", None)
        if hasattr(each, "FontMatrix"):
            del each.FontMatrix
    rename(font, family)
    save(font, out)


def composite():
    """The name-keyed font, with "é" drawn by endchar from "e" and "´"."""
    font = reload("name_keyed.otf")
    glyphs, cmap = font.getGlyphSet(), font.getBestCmap()

    def bounds(name):
        pen = BoundsPen(glyphs)
        glyphs[name].draw(pen)
        return pen.bounds

    base, accent, whole = (bounds(cmap[c]) for c in (0x65, 0xB4, 0xE9))
    charstring = font["CFF "].cff[0].CharStrings[cmap[0xE9]]
    charstring.decompile()
    charstring.program = [
        font["hmtx"][cmap[0xE9]][0] - charstring.private.nominalWidthX,
        round((base[0] + base[2] - accent[0] - accent[2]) / 2 + 20),
        round(whole[3] - accent[3]),
        101,  # "e" and "acute" in Standard Encoding
        194,
        "endchar",
    ]
    charstring.bytecode = None
    rename(font, "Glyph Test Composite")
    save(font, "composite.otf")


def sequences():
    """Noto Sans JP's variants, in both formats, with the bounding box of the
    whole font: from -1.048 em to 1.808 em, where its lines are 1.448 em."""
    font = source("NotoSansJP-Regular.otf")
    box = {key: getattr(font["head"], key) for key in ("xMin", "yMin", "xMax", "yMax")}
    glyphs = {}
    for table in font["cmap"].tables:
        if table.format == 14:
            for selector, entries in table.uvsDict.items():
                glyphs |= {(base, selector): glyph for base, glyph in entries if glyph}
    for table in font["cmap"].tables:
        if table.isUnicode() and table.format in (4, 12):
            table.cmap |= {named: glyphs[pair] for pair, named in SEQUENCES.items()}
    text = ASCII + "葛飾\u3402\u8fbb\u845b\U00020bb7é" + "".join(map(chr, SEQUENCES.values()))
    text += "".join(sorted({chr(selector) for _base, selector in SEQUENCES}))
    font = cut(font, text, "Glyph Test Sequences")
    font.recalcBBoxes = False
    for key, value in box.items():
        setattr(font["head"], key, value)
    save(font, "sequences.otf")
    save(truetype(reload("sequences.otf"), box), "sequences.ttf")


def truetype(font, box):
    """The same font with its outlines as TrueType ones."""
    glyphs, order = font.getGlyphSet(), font.getGlyphOrder()
    glyf = newTable("glyf")
    glyf.glyphOrder, glyf.glyphs = order, {}
    for name in order:
        pen = TTGlyphPen(None)
        glyphs[name].draw(Cu2QuPen(pen, 1.0, reverse_direction=True))
        glyf.glyphs[name] = pen.glyph()
    for name in order:
        glyf.glyphs[name].recalcBounds(glyf)
        width, _ = font["hmtx"][name]
        font["hmtx"][name] = (width, getattr(glyf.glyphs[name], "xMin", 0))
    font["loca"], font["glyf"] = newTable("loca"), glyf
    maxp = font["maxp"]
    maxp.tableVersion = 0x00010000
    for key in (
        "maxTwilightPoints maxStorage maxFunctionDefs maxInstructionDefs maxStackElements "
        "maxSizeOfInstructions maxPoints maxContours maxCompositePoints maxCompositeContours "
        "maxComponentElements maxComponentDepth"
    ).split():
        setattr(maxp, key, 0)
    maxp.maxZones = 1
    maxp.recalc(font)
    del font["CFF "]
    if "VORG" in font:
        del font["VORG"]
    font["post"].formatType = 3.0
    font.sfntVersion = "\x00\x01\x00\x00"
    font.recalcBBoxes = False
    for key, value in box.items():
        setattr(font["head"], key, value)
    rename(font, "Glyph Test Sequences TrueType")
    return font


serif = source("SourceSerif4-Regular.otf")
save(cut(serif, ASCII + "éÉèŻżłćóï—€´\u02bb\u2018", "Glyph Test Serif"), "name_keyed.otf")
save(cut(source("NotoSansJP-Regular.otf"), ASCII + CJK + SELECTORS, "Glyph Test Gothic"), "cid_keyed.otf")
save(
    cut(source("ShipporiMincho-Regular.ttf"), ASCII + CJK, "Glyph Test Mincho", hinting=False),
    "truetype.ttf",
)
scaled("name_keyed.otf", "name_keyed_2048.otf", "Glyph Test Serif 2048")
scaled("cid_keyed.otf", "cid_keyed_2048.otf", "Glyph Test Gothic 2048")
composite()
sequences()
