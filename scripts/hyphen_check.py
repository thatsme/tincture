r"""Check Tincture's hyphenation against pyphen, which shares no code with it.

Runs in the `checks` container, after
`docker compose -f scripts/compose.yaml run --rm`:

    checks scripts/hyphen_check.py WORDS              check every word
    checks scripts/hyphen_check.py WORDS --self-test  prove the check can fail

WORDS is what `mix run scripts/hyphen_words.exs WORDS` wrote. pyphen is given
the project's own patterns, from priv/hyphen/, so the two must agree on every
word. A word in the exceptions of a pattern file must be broken as it is there.

Every pattern has to occur in a word, or the check fails: one that never
occurs is one that has not been checked. Only a pattern for a whole word of
four letters or fewer is left out, since such a word is never broken.

--self-test removes a break from each word, or adds one where it has none, and
every change must be caught.
"""

import sys
import tempfile
from pathlib import Path

import pyphen

PATTERNS = Path(__file__).resolve().parent.parent / "priv" / "hyphen"
FILES = {
    "en_gb": "hyph_en_GB.dic",
    "da_dk": "hyph_da_DK.dic",
    "fi_fi": "hyph_fi_FI.dic",
    "nb_no": "hyph_nb_NO.dic",
    "sv_se": "hyph_sv_SE.dic",
}

LONGEST = 10  # letters and dots in a pattern


def read(file):
    """The patterns of a file and its exceptions, by word."""
    lines = (PATTERNS / file).read_text(encoding="latin-1").splitlines()[1:]
    entries = [entry for line in lines for entry in line.split("%")[0].split()]
    patterns = [entry for entry in entries if any(map(str.isdigit, entry))]
    others = [entry for entry in entries if not any(map(str.isdigit, entry)) and "-" in entry]
    return patterns, {entry.replace("-", ""): entry for entry in others}


def dictionary(patterns, folder, locale):
    path = Path(folder) / f"{locale}.dic"
    path.write_text("UTF-8\n" + "\n".join(patterns) + "\n", encoding="utf-8")
    return pyphen.Pyphen(filename=str(path), left=2, right=2)


def change(broken):
    """The word with its first break gone, or with one where it has none."""
    return broken.replace("-", "", 1) if "-" in broken else f"{broken[:3]}-{broken[3:]}"


def main():
    self_test = "--self-test" in sys.argv
    [words] = [arg for arg in sys.argv[1:] if arg != "--self-test"]
    by_locale = {locale: [] for locale in FILES}
    for line in Path(words).read_text(encoding="utf-8").splitlines():
        locale, word, broken = line.split("\t")
        by_locale[locale].append((word, broken))

    failed = False
    for locale, file in FILES.items():
        patterns, exceptions = read(file)
        with tempfile.TemporaryDirectory() as folder:
            reference = dictionary(patterns, folder, locale)

        wrong = []
        for word, broken in by_locale[locale]:
            expected = exceptions.get(word) or reference.inserted(word)
            if self_test:
                broken = change(broken)
            if broken != expected:
                wrong.append(f"{word}: {broken}, and not {expected}")

        found = {
            f".{word}."[start:end]
            for word, _broken in by_locale[locale]
            for start in range(len(word) + 2)
            for end in range(start + 1, min(start + LONGEST, len(word) + 2) + 1)
        }
        letters = {"".join(c for c in pattern if not c.isdigit()) for pattern in patterns}
        letters = {p for p in letters if not (p[0] == p[-1] == "." and len(p) <= 6)}
        assert max(map(len, letters)) <= LONGEST
        unused = sorted(letters - found)
        missing = sorted(set(exceptions) - {word for word, _broken in by_locale[locale]})

        count = len(by_locale[locale])
        if self_test:
            ok = count > 0 and len(wrong) == count
            print(f"{'PASS' if ok else 'FAIL'}  {locale}: {len(wrong)} of {count} changes caught")
        else:
            ok = count > 0 and not (wrong or unused or missing)
            print(
                f"{'PASS' if ok else 'FAIL'}  {locale}: {count - len(wrong)} of {count} words as"
                f" expected, {len(letters) - len(unused)} of {len(letters)} patterns used,"
                f" {len(exceptions) - len(missing)} of {len(exceptions)} exceptions"
            )
            for note in wrong[:10] + [f"unused: {p}" for p in unused[:10]] + missing[:10]:
                print(f"      {note}")
        failed = failed or not ok

    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
