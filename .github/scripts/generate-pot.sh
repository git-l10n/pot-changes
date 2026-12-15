#!/usr/bin/env bash
set -eo pipefail

# Match Git's ci/lib.sh parallelism for this build only.
jobs=$(nproc)
jobs=$((2 * jobs))
make -C git -j"$jobs" pot
if [[ ! -f git/po/git.pot || ! -r git/po/git.pot || ! -s git/po/git.pot ]]
then
  echo "Missing, unreadable or empty git/po/git.pot" >&2
  exit 1
fi
if test ! -f pot-changes/po/git.pot; then
  cp git/po/git.pot pot-changes/po/git.pot
  cd pot-changes
  git add po/git.pot
  git commit -m "Initialize po/git.pot"
  echo "initialized=true" >>"$GITHUB_OUTPUT"
fi
