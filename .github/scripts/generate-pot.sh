#!/usr/bin/env bash
set -eo pipefail

make -C git pot
[[ -f git/po/git.pot && -r git/po/git.pot && -s git/po/git.pot ]]
if test ! -f pot-changes/po/git.pot; then
  cp git/po/git.pot pot-changes/po/git.pot
  cd pot-changes
  git add po/git.pot
  git commit -m "Initialize po/git.pot"
  echo "initialized=true" >>"$GITHUB_OUTPUT"
fi
