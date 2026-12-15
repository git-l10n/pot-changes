#!/usr/bin/env bash
set -eo pipefail

publication=Failed
report=-
if test "$STATUS" = skip
then
  publication=Skipped
elif test "$PUSH_RESULT" = success
then
  if test "$INITIALIZED" = true
  then
    publication="Published (initialized)"
  elif test -n "$REPORT_PATH"
  then
    publication="Published (POT updated)"
    report=$REPORT_PATH
  elif test -n "$ARCHIVED"
  then
    publication="Published (footprint updated)"
  else
    publication="Published (footprint only)"
  fi
  if test -n "$ARCHIVED"
  then
    publication="$publication, archived $ARCHIVED"
  fi
fi
case "$CHECK_RC" in
  '') check="Not checked" ;;
  0) check=Passed ;;
  *) check="Failed ($CHECK_RC)" ;;
esac
if test "$UNCERTAIN" = true
then
  check="Uncertain — 结果不确定（check-po 255）"
fi
{
  echo '| Branch | Source OID | Publication | check-po | Report |'
  echo '| --- | --- | --- | --- | --- |'
  printf '| pot/%s | %s | %s | %s | %s |\n' \
    "$BRANCH" "${SOURCE_OID:--}" "$publication" "$check" "$report"
} >>"$GITHUB_STEP_SUMMARY"
