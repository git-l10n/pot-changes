#!/usr/bin/env bash
set -eo pipefail

normalize () {
  msgcat --no-location --no-wrap "$1" | sed '1,/^$/d'
}

append_diff () {
  local diff=$1 timestamp rc
  timestamp=$(date -R)
  printf "\n\n#################### %s ####################\n\n" "$timestamp" >>"$diff"
  rc=0
  { diff -u po/git.pot.old po/git.pot.new || rc=$?; } >>"$diff"
  if test "$rc" != 1
  then
    echo "Unexpected unified diff status: $rc" >&2
    return 1
  fi
}

require_config () {
  local file
  for file in Documentation/config/*.{txt,adoc}
  do
    if [[ -f "$file" && -r "$file" ]]
    then
      return 0
    fi
  done
  echo "Missing readable Documentation/config files" >&2
  return 1
}

append_diagnostics () {
  local diff=$1 diagnostics=$2 rc=$3
  case "$rc" in
    0) ;;
    255)
      LC_ALL=C grep '[^[:space:]]' "$diagnostics" >/dev/null
      echo "uncertain=true" >>"$GITHUB_OUTPUT"
      echo "::warning::结果不确定（check-po 255）"
      printf '\n结果不确定（check-po 255）\n' >>"$diff" ;;
    *)
      # Escape both Actions command prefixes (:: and ##[).
      LC_ALL=C sed 's/:/%3A/g; s/#/%23/g' "$diagnostics" >&2
      return "$rc" ;;
  esac
  test -r "$diagnostics"
  if test -s "$diagnostics"
  then
    printf "\n\n-------------------- git-po-helper check-po po/git.pot --------------------\n\n" >>"$diff"
    cat "$diagnostics" >>"$diff"
  fi
}

check_pot () {
  local diagnostics statuses rc
  cd ../git
  git-po-helper version
  require_config

  # Check the writer separately, even if the helper ignores I/O errors.
  diagnostics=$(mktemp "$RUNNER_TEMP/check-pot.XXXXXXXX")
  set +e
  git-po-helper check-po po/git.pot 2>&1 | cat >"$diagnostics"
  statuses=("${PIPESTATUS[@]}")
  set -e
  rc=${statuses[0]}
  echo "check-po exited with $rc"
  echo "check_status=$rc" >>"$GITHUB_OUTPUT"
  test "${statuses[1]}" = 0
  cd ../pot-changes
  append_diagnostics "$1" "$diagnostics" "$rc"
}

cd pot-changes
mv ../footprint.remote .latest-footprint
git add .latest-footprint
normalize po/git.pot >po/git.pot.old
normalize ../git/po/git.pot >po/git.pot.new
date=$(date "+%Y-%m-%d")
if diff -q po/git.pot.old po/git.pot.new
then
  message="no l10n changes on $date"
  report_msg="** nothing changed in 'po/git.pot' on $date **"
else
  rc=$?
  if test "$rc" != 1
  then
    exit "$rc"
  fi
  diff="$date.diff"
  append_diff "$diff"
  check_pot "$diff"
  cp ../git/po/git.pot po/git.pot
  git add po/git.pot "$diff"
  echo "path=$diff" >>"$GITHUB_OUTPUT"
  message="l10n: $BRANCH: changes of git.pot in $diff"
  report_msg="** changes of 'po/git.pot' is reported in $diff **"
fi
if git diff --cached --quiet
then
  echo "Nothing staged"
  exit 0
else
  test "$?" = 1
fi
# Archive only when there is already an update to publish.
archived=$(python3 -I ../.github/scripts/archive-diffs.py "$date")
if ((archived > 0))
then
  echo "Archived $archived daily reports"
  echo "archived=$archived" >>"$GITHUB_OUTPUT"
  message="$message (archived $archived reports)"
fi
git commit -m "$message"
printf 'report=%s\nready=true\n' "$report_msg" >>"$GITHUB_OUTPUT"
