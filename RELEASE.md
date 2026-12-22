# Release Checklist

Releases are published to Hex.pm **manually, by a maintainer**, with
`mix hex.publish`. That is how 0.1.0 went out, and it is deliberate: the upload
is the one step that cannot be undone, so it stays a decision rather than a
consequence of pushing a tag.

There is no publish workflow. One existed, fired on the `v0.1.0` tag with no
`HEX_API_KEY` configured, failed, and was removed rather than left sitting red.
**Tagging records the release on GitHub; it does not publish to Hex.**

Should this ever move into CI, it needs a Hex API key with `api:write` held as a
repository secret, and a workflow triggered on `v*` tags that verifies the tag
matches `@version` in `mix.exs` before uploading.

## Before every release

Everything here has to pass locally before the tag is pushed. CI runs the same
gates, but a failure discovered after tagging costs a version number.

1. **The Lint and Test gates CI runs, in the same order.**

       mix check

   That alias is `format --check-formatted`, the absolute-path self-test and
   scan, the line-ending self-test and scan, `compile --force
   --warnings-as-errors`, `credo --strict`, `dialyzer`, and `coveralls`. The
   coverage floor lives in `coveralls.json`. The two checks are scripts
   rather than Mix tasks; the alias runs them through `mix cmd`, and they can
   also be run on their own:

       elixir scripts/check_absolute_paths.exs --self-test
       elixir scripts/check_absolute_paths.exs
       elixir scripts/check_line_endings.exs --self-test
       elixir scripts/check_line_endings.exs

   The line-ending check reads the working tree, not the index: a tool that
   writes CRLF on Windows leaves the file that way until it is committed.

   The Examples job's gates are steps 2 and 3.

2. **The examples, three ways.**

       mix examples
       TINCTURE_EXAMPLES_NO_FONTS=1 mix examples
       TINCTURE_EXAMPLES_UNCOMPRESSED=1 mix examples
       elixir scripts/check_uncompressed_examples.exs

   The second run forces the standard-14 fallback, which is what a machine with
   no fonts installed gets — a slim container, or a Windows box without the
   candidate families. All three must complete. Examples are not covered by the
   test suite, and they are the first thing a reader runs.

   The third builds every example with `compress: false`, into
   `tmp/examples-uncompressed/`, and the check compares each with its pinned
   bytes in `scripts/uncompressed_examples.tsv`: the bytes 0.4.1, the release
   before compression, wrote, unless the example itself has changed since.
   It shows that compression is the only thing that changed in the output.

   `examples/output/*.pdf` are committed and are reproducible: the examples
   embed a font vendored under `examples/fonts/`, so regenerating on any
   machine gives identical bytes and a diff there means something actually
   changed. CI checks this on every commit. Identical bytes also need classic
   zlib, which compresses the streams: 1.2.11 to 1.3.1 were measured
   identical, and CI uses 1.3.1. zlib-ng, the system zlib on Fedora 40 and
   later, writes different bytes; `test/tincture/zlib_canary_test.exs` is the
   one test that fails on such a machine, and says why. The two exceptions are
   `signed.pdf` and `signed_archival.pdf`, which differ on every run because
   each example mints a new key: CI compares them with their committed bytes
   outside the signature's `/Contents` instead, as can be done locally after
   `mix examples`:

       elixir scripts/compare_outside_contents.exs \
         examples/output/signed.pdf examples/output/signed_archival.pdf

3. **The validators, against the documents that exercise the features.**

       verapdf --flavour ua1 examples/output/compliant.pdf
       verapdf --flavour ua1 examples/output/accessible.pdf
       verapdf --flavour 2b  examples/output/archival.pdf
       verapdf --flavour 2u  examples/output/archival.pdf
       verapdf --flavour 2a  examples/output/archival.pdf
       verapdf --flavour ua1 examples/output/archival.pdf
       verapdf --flavour 3b  examples/output/attached_files.pdf
       verapdf --flavour 3u  examples/output/attached_files.pdf
       verapdf --flavour 3a  examples/output/facturx.pdf
       verapdf --flavour ua1 examples/output/facturx.pdf
       verapdf --flavour 2b  examples/output/archival_form.pdf
       verapdf --flavour 2u  examples/output/archival_form.pdf
       verapdf --flavour 2a  examples/output/archival_form.pdf
       verapdf --flavour ua1 examples/output/archival_form.pdf
       verapdf --flavour ua1 examples/output/tagged_form.pdf
       verapdf --flavour 2b  examples/output/signed_archival.pdf
       verapdf --flavour 2u  examples/output/signed_archival.pdf
       verapdf --flavour 2a  examples/output/signed_archival.pdf
       verapdf --flavour ua1 examples/output/signed_archival.pdf
       verapdf --flavour ua1 "examples/output/linked/Main-report.pdf"
       verapdf --flavour ua1 "examples/output/linked/Attached documents/Appendix-A.pdf"

   `verapdf` here is version 1.30.2, installed or in its container:

       verapdf() { docker compose -f scripts/compose.yaml run --rm verapdf "$@"; }

   The electronic invoices, in every profile, and the syntax of every example:

       mix run scripts/facturx_check.exs
       docker compose -f scripts/compose.yaml run --rm checks scripts/invoice_check.py
       docker compose -f scripts/compose.yaml run --rm checks scripts/syntax_check.py

   All must report `PASS`. CI runs the same ones, listed in the Examples
   job of `.github/workflows/ci.yml`, and uploads the reports, so
   this is a pre-flight rather than the only run — but veraPDF belongs on the
   machine where the work happens too: a conformance question that has to wait
   for a tool somewhere else is a question that gets answered by reasoning
   instead.

   Read the pass with the corpus in mind. veraPDF scores rules, not features,
   and a rule with nothing to match counts as passed — which is how 0.1.0 and
   0.2.0 scored 106/106 on PDF/UA while writing link annotations that were
   unreachable from the structure tree. `compliant.pdf` had no links in it. So
   when a release adds a construct, the checklist question is not "does the
   corpus still pass" but **"does the corpus emit the new construct at all?"**
   If it does not, the rules covering it have never run.

4. **The PAC claim still describes audited files.**

   The README, ROADMAP and `examples/README.md` cite each PAC audit by date
   and by the commit whose files it ran on. `scripts/pac_audits.tsv` lists the
   latest audit of each PDF/UA document, and this compares each with the
   release commit:

       elixir scripts/pac_audit.exs

   Each document is compared with the commit of its own audit. The README also
   lists each file's SHA-256.

   The comparison is of committed files, so a regenerated
   `signed_archival.pdf`, which differs only in its signature, does not
   count. If none changed, the claim stands as written. The script copies any
   that did to `tmp/pac/<commit>/`. For those, either run PAC on the copies,
   save its reports beside them, and update the date and commit everywhere the
   claim appears and in `scripts/pac_audits.tsv`, or leave the claim citing the
   older commit exactly as it is, so it still names the files that were
   audited. A PAC result must never come to describe files nobody ran it on.
   veraPDF does not need this step: it runs on every commit.

   Text extraction needs no manual step for most releases: CI checks the text
   of every example in PDFium and pdf.js (`scripts/text_check.py`). Acrobat
   Reader rejects some font maps both of those accept, so a release that
   changes how fonts or form fields are written also has its text copied out
   of Reader and compared with `test/expected_text/`.

5. **The docs build clean.**

       mix docs --output tmp/docs-check

   The output goes to `tmp/` so `doc/` is never written: on a machine where
   `doc/` holds a checkout of the generated documentation, a plain `mix docs`
   rewrites it.

6. **The package builds, and contains what it should.**

       mix run scripts/check_package.exs

   CI runs it on every push. It builds the package without publishing it, and
   checks that it holds exactly the tracked files `files:` names, and works
   from a new project that has it as its only dependency.

   `examples/` and `docs/` are deliberately not shipped — see `files:` in
   `mix.exs`, and the script fails if one is in the package. Compare the file
   list, in `tmp/package/tincture/`, with the previous release's: every path added or removed should be one the release meant to
   add or remove.

7. **CHANGELOG is honest.**

   - Move everything under `## [Unreleased]` to a new `## [X.Y.Z] — YYYY-MM-DD`
     heading, leaving `[Unreleased]` empty.
   - Update the link definitions at the foot of the file: the `[Unreleased]`
     compare link points at the new tag, and a new `[X.Y.Z]` release link is
     added.
   - Anything shipped in `lib/` belongs in there. Code that reaches users
     without a changelog entry is how a release becomes hard to describe.

8. **Version and counts.**

   - Bump `@version` in `mix.exs`.
   - Update the test count and coverage in `README.md` and `ROADMAP.md`.
     `mix test` prints the count. Coverage is stated two ways. First, the
     enforced floor: `minimum_coverage` in `coveralls.json`, quoted as "CI
     fails below N%". Second, the measured value: the `[TOTAL]` that the Lint
     job's `mix coveralls` printed on the release head, quoted as "N% in CI at
     X.Y.Z". If the CI runs on the release branch printed different figures,
     quote the lowest and highest instead, as "A–B% in CI at X.Y.Z". A local
     run is not used.
   - Re-derive the veraPDF rule and check counts the documentation quotes "at
     X.Y.Z", from the `verapdf-reports` artifact of the CI run on the release
     commit (`<details passedRules … passedChecks …>` in each report), and
     update every place that quotes them: `README.md`, `ROADMAP.md` and
     `examples/README.md`. Change "at X.Y.Z" to the new version even where a
     count has not moved, so every figure names the release it was measured
     at.
   - Every verification claim names the tool that checks it, and that check is
     a CI step or a test, never a tool run once by hand. The one exception is
     the PAC audit, which cites its date and the commit it ran on (step 4).

9. **ROADMAP reflects what just shipped.** Move completed items out of "next"
   and strike them through in their section, as the existing entries do.

## Publishing

Every command here runs from the repository root, in Git Bash on Windows or a
shell on macOS. Two steps need the maintainer's Hex credentials, and so must
run on the machine that holds them: the pre-flight in step 2, and
`mix hex.publish` in step 4. Tagging and the GitHub release need push access
to the repository and an authenticated `gh`, and can run anywhere that has
them.

1. Commit the version bump and changelog, and let CI go green on `main`.
2. **Pre-flight, on the machine that will publish, before anything is
   tagged:**

       mix hex.user whoami

   It must name the maintainer account. If it fails — a key can be revoked on
   hex.pm while its local copy still decrypts — re-authenticate with
   `mix hex.user auth` now. A pushed tag whose upload then fails is the state
   this prevents: the tag is public, and the package is not.
3. Tag, with an annotated tag, and push only that tag:

       git tag -a vX.Y.Z -m "vX.Y.Z"
       git push origin vX.Y.Z

   `--tags` would push every local tag, including any that were never meant to
   leave the machine.

4. Publish to Hex, from the machine that passed step 2, from a fresh worktree
   of the tag:

       git worktree add tmp/publish vX.Y.Z
       cd tmp/publish
       mix deps.get
       mix hex.publish
       cd ../..
       git worktree remove tmp/publish

   This uploads the package *and* the documentation, and asks for confirmation
   before doing either. Check the file list it prints: `examples/` and `docs/`
   should not be in it.

   If `git worktree remove` refuses, list what is inside first:

       git -C tmp/publish status --porcelain --ignored

   Add `--force` only when the only extra content is gitignored build output —
   `deps/`, `_build/`, `doc/`. Anything else is a stop: something reached the
   worktree that is not in the tag, and the package may have carried it.

   The worktree is what makes the upload exactly the tagged tree. It holds
   nothing but the tag's files, so no uncommitted change or untracked file in
   the working copy can reach the package. And it has no `doc/`, which is
   gitignored, so `mix hex.publish` builds the documentation from empty. A
   `doc/` left over from an earlier build can keep assets that the new pages no
   longer match, such as a previous release's sidebar and search index, and
   whatever is in `doc/` is what HexDocs receives.

5. Confirm <https://hex.pm/packages/tincture> lists the new release, and
   <https://hexdocs.pm/tincture> serves its docs. Pull the published tarball
   and check it contains what the tag does — the upload is what users get, and
   it is the artifact worth verifying rather than the plan:

       curl -sL -o tmp/t.tar https://repo.hex.pm/tarballs/tincture-X.Y.Z.tar

6. **Create the GitHub release, from the tag, after Hex.**

   The ordering is deliberate. A GitHub release announcing a version that then
   fails to publish is a public promise you have to retract; `mix hex.publish`
   can still fail at that point on auth or on something in the file list. A
   published package whose release entry lags by ten minutes misleads nobody.
   The HexDocs URL also does not exist until you publish, so writing the body
   first means links that 404.

       gh release create vX.Y.Z -R thatsme/tincture \
         --title "vX.Y.Z — what changed" \
         --notes-file body.md --verify-tag verapdf-reports/*.xml

   The body pastes, **verbatim**, the version's lead paragraphs (when it has
   them) and whichever of its `### Breaking`, `### Upgrading from …`,
   `### Deprecated`, `### Changed` and `### Fixed` sections it has. Do not
   summarise them. Deprecations belong there for the same reason as
   behaviour changes: they are what an upgrader has to act on before the next
   release turns them into errors. Behaviour breaks are the most valuable
   content in a release and should not live only in a file inside the package —
   0.3.0 renumbered objects in tagged documents and made `export/2` refuse
   documents it had previously written, and someone upgrading needs to meet
   that before their build does.

   **Attach the veraPDF XML reports as release assets.** CI uploads them as a
   build artifact, and build artifacts expire — ninety days by default. Release
   assets do not. A conformance claim whose evidence has expired is a claim
   people have to take on trust again, which is the thing this project is
   trying not to ask of them. Take the reports from the run that validated the
   tagged commit, into `verapdf-reports/`, which `.gitignore` excludes. Empty
   it first, in the same command block: the folder outlives a release, and the
   `*.xml` glob above would attach a previous release's reports alongside the
   new ones.

       rm -rf verapdf-reports
       gh run download <run-id> -R thatsme/tincture -n verapdf-reports -D verapdf-reports

   Then confirm the run validated the tagged commit. The two hashes must be
   equal:

       gh run view <run-id> -R thatsme/tincture --json headSha --jq .headSha
       git rev-parse 'vX.Y.Z^{commit}'

   Use `^{commit}`: an annotated tag's own hash is the tag object's, not the
   commit's, so comparing against the bare tag name never matches.

   `-R` keeps every `gh` command on this repository. In a clone that also
   carries an `upstream` remote, `gh` without it can resolve to that repository
   instead.

## After publishing

- Bump the ElixirForum thread with what changed. Link the changelog section
  rather than restating it, and lead with the thing a reader can see.

## Notes

- The tag must match `mix.exs` exactly — `v0.2.0` for `version: "0.2.0"`.
- **A tag may be re-cut before publishing, never after.** Until a version
  exists on Hex nothing has consumed the tag, and a tag that does not reproduce
  the published tarball is worse than one that moved once. Check what actually
  changed: only the paths in `files:` affect the package, so a commit touching
  `docs/`, `examples/` or `test/` leaves the tarball identical and the tag can
  stay. Once `mix hex.publish` has run, the tag is a permanent record of what
  was uploaded and the next change is a new version.
- A Hex release cannot be unpublished after an hour, and a version number can
  never be reused. Check the file list `mix hex.publish` prints before saying
  yes to it.
- `0.x` means the API may still move. Say so in the release notes when it does.
