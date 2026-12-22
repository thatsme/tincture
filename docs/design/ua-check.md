# An accessibility check beyond veraPDF

Status: **stage 1 done**: rules 1 to 7, in `scripts/ua_check.py`. Rule 8, text
contrast, is not started.

## The case

veraPDF runs on every commit and checks the machine rules of PDF/UA-1. PAC, a
second checker, has found defects veraPDF passes. PAC is a Windows desktop
application with no command line, so it runs by hand, on a release's files, and
a defect it would catch can sit in the tree until then. Its vendor sells the
same engine as a licensed service; this project does not use it.

This is a check of our own, run in CI on every PDF/UA example, for the
rules PAC has shown to matter and veraPDF does not cover. PAC then remains as
an occasional independent audit instead of a step in most releases.

## What PAC has found

PAC 2026.1 ran three times on 2026-10-19 on the five PDF/UA examples of that
time, at three commits:

| Run | Files at | PAC's PDF/UA result |
|---|---|---|
| 1 | `347fb9b` | PDF Syntax fails on `compliant`, `accessible` and `archival` |
| 2 | `7e00fa2` | Syntax passes; a figure fails on `compliant` and `accessible`; structure warnings on four files |
| 3 | `4a75f1e` | 0 errors, 0 warnings on all five |

Its separate Quality section also reported headings without bookmarks in run
2, and reports two warnings about the footnote in `compliant.pdf` to this day.

All three commits are on `main`, so the failing files can be read from git.
That makes them calibration data: a check can be held to PAC's own verdicts.

## The rules reproduce PAC's findings

Measured on 2026-12-22 with rules 1 to 6 below. `--calibrate` holds the check
to this table:

| Rule | Run 1 | Run 2 | Run 3 |
|---|---|---|---|
| 1. Paint with no path | compliant 1, accessible 7, archival 2 | none | none |
| 2. Figure with no `/BBox` | compliant 1, accessible 1 | the same | none |
| 3. Inline element with no block placement | compliant 3, accessible 1, archival 1, Main-report 4 | the same | none |
| 4. Headings with no outline | all five | all five | none |
| 5. Note with no `Lbl` | compliant 1 | compliant 1 | compliant 1 |
| 6. Note never referenced | compliant 1 | compliant 1 | compliant 1 |

Against PAC:

- **Rule 1** finds something in exactly the three files whose PDF Syntax
  failed. The counts differ: PAC reported 28, 16 and 15 failures there and no
  Content or Fonts result, so its number does not count painting operators.
- **Rules 2 and 3** give PAC's counts in run 2, file by file.
- **Rule 4** is wider than what was recorded from PAC, which named
  `accessible` and `archival`. The other three had headings and no outline
  too.
- **Rules 5 and 6** are the two standing Quality warnings.
- On the three PDF/UA examples added since, which PAC passes, the check
  reports nothing.

## The rules

| # | Rule | Level | Proven by |
|---|---|---|---|
| 1 | A painting operator has a path to paint | error | run 1 |
| 2 | A `Figure` on one page has a `/BBox` inside the page | error | runs 1, 2 |
| 3 | An inline element directly in a grouping element has `/Placement /Block` | error | runs 1, 2 |
| 4 | A document with headings has an outline | error | runs 1, 2 |
| 5 | A `Note` contains a `Lbl` | advisory | all runs |
| 6 | A `Note` is referenced from the text | advisory | all runs |
| 7 | Marked content opens and closes within one content stream | error | built fault |
| 8 | Text contrasts with what is behind it, by WCAG 2's 4.5:1 and 3:1 | to be measured | built fault |

No PAC run in the project's history has failed rules 7 and 8. A broken copy of
an example, made by the check's self-test, has to prove each one, and there is
no PAC verdict to compare it with.

Rule 8 is not settled. It needs each piece of text's colour and the pixels
behind it, over gradients and images too. It is built last, and only if it
gives no false finding on the examples.

A rule that proves itself here is a candidate for
`Tincture.pdf_ua_violations/1`, which protects a caller's document where this
check protects the examples.

## What existing tools cover

Measured on 2026-12-22 with veraPDF 1.30.2, on the files of the three PAC runs
and on copies of `compliant.pdf` broken on purpose:

| | `--flavour ua1` | WCAG 2.2 Complete profile |
|---|---|---|
| The files PAC failed in runs 1 and 2 | all pass, 106 of 106 rules | pass, 152 of 152 rules |
| `H2` changed to `H4`, a skipped level | **fails**, 7.4.2-1 | passes |
| `/Scope` removed from every `TH` | **fails**, 7.5-1 | passes |
| The last `EMC` removed | **fails**, 7.1-3 | not run |
| An extra `EMC` added | passes, with a logged warning | not run |
| All text recoloured to 93% grey on the page's own background | passes | passes |

- **Heading order and table headers need no rule here.** The PDF/UA-1 profile
  that already runs in CI covers both.
- **Rule 7 stays** for the extra `EMC`, which only a log line mentions.
- **veraPDF's WCAG 2.2 profiles** are in its profile repository, which calls
  them experimental. Loaded with `--profile`, they found nothing PAC found,
  and did not notice the grey text.
- **[pdfa11y](https://github.com/speedata/pdfa11y)** (MIT, command line) was
  read about, not run. Its documentation lists no check for painting without
  a path, `/BBox`, `/Placement` or contrast. It does list outlines on
  multi-page documents, and `Note` references.

So no open-source tool found covers rules 1 to 3, which are most of what PAC
caught.

## Shape

`scripts/ua_check.py`, in the Viewer CI job, which already installs pikepdf
and PDFium.

- **It shares no code with the library.** It reads the finished file through
  pikepdf, so a mistake in Tincture's model of a document is not repeated in
  the check. `test/support/structure_layout.ex` and
  `test/support/content_stream_state.ex` already cover rules 1 to 4 from the
  bytes, and stay. Their reader handles only files as Tincture writes them
  today; pikepdf also reads compressed streams, object streams, and files
  from other producers.
- **The documents** are those in `scripts/pac_audits.tsv`, which must equal
  the ones CI validates as PDF/UA-1.
- **An error** fails the job.
- **An advisory** fails the job unless it is listed as known. A listed one
  that no longer occurs fails too, so the list cannot go stale. It starts with
  the two footnote advisories.
- **`--calibrate`** reads the files of the three runs from git and requires
  the table above, exactly. CI runs it, which needs the job's checkout to
  fetch history.
- **`--self-test`** breaks a copy of an example once per error rule and
  requires that rule, and no other, to report it. The two advisories already
  occur in that example, so there it repairs the footnote, and requires that
  advisory alone to go.
- **A rule with nothing to match is reported**, not counted as a pass: the
  output names, per rule, how many elements it looked at across all
  documents, and zero fails the job.

## What it may claim

A pass means the examples keep these rules. It does not mean PAC passes them,
and the documentation never says so. The check finds only what is on the list,
and PAC's worth is that somebody else wrote its list.

So a PAC run is still needed:

- when an example first emits a kind of construct no audited file has;
- before a release whose documentation cites a new audit.

A PAC finding this check missed becomes a new rule, with the failing file as
its calibration.

`scripts/pac_audit.exs` keeps listing the documents that changed since their
audit, and the documentation keeps citing each audit by the commit it ran on.

## Stages

1. ~~Rules 1 to 7, `--calibrate`, `--self-test`, and the CI step.~~ Done.
2. Rule 8: measure it on the examples first, then decide.

The footnote in `compliant.pdf` is a separate change: giving `Note` a `Lbl`
and a reference would clear both advisories, and needs a look at what the
library lets a caller express.
