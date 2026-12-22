#!/bin/sh
# Makes a file with each fault in the Matterhorn Protocol, and requires that
# it is noticed. See scripts/matterhorn_check.py. From the repository root:
#
#     sh scripts/matterhorn_check.sh
set -eu

run() { docker compose -f scripts/compose.yaml run --rm -T "$@" </dev/null; }
examples=$(sed -n 's/^ *ua1 \(.*\)$/examples\/output\/\1.pdf/p' .github/workflows/ci.yml)

# Made here, since a container would make it as root, and the reports are
# moved into it from outside.
mkdir -p tmp/matterhorn
run checks scripts/matterhorn_check.py --build

# veraPDF exits with 1 when a file does not conform, which these must not.
{ run verapdf --flavour ua1 --format xml --recurse tmp/matterhorn > tmp/matterhorn-report.xml || true; } &
IFS='
'
# shellcheck disable=SC2086
run verapdf --flavour ua1 --success --format xml $examples > tmp/matterhorn-examples.xml
wait
mv tmp/matterhorn-report.xml tmp/matterhorn/report.xml
mv tmp/matterhorn-examples.xml tmp/matterhorn/examples.xml

run checks scripts/matterhorn_check.py --verify
