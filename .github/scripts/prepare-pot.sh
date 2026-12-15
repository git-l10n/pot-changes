#!/usr/bin/env bash
set -eo pipefail

upstream=https://github.com/git/git.git
target="https://github.com/$GITHUB_REPOSITORY"
ref="refs/heads/$BRANCH"
pot_ref="refs/heads/pot/$BRANCH"

# Only ls-remote's explicit no-match result means an absent ref.
lookup () {
  local line oid attempt
  for attempt in 1 2 3
  do
    if line=$(git ls-remote --exit-code "$1" "$2")
    then
      oid=${line%%$'\t'*}
      if [[ $oid =~ ^[0-9a-f]{40}$ && $line == "$oid"$'\t'"$2" ]]
      then
        echo "$oid"
        return 0
      fi
      echo "Invalid ls-remote response for $2" >&2
      return 1
    elif test "$?" = 2
    then
      return 0
    fi
    sleep "$attempt"
  done
  return 1
}

skip_if_current () {
  local current
  current=$(lookup "$target" "$pot_ref")
  if test "$current" != "$target_oid"
  then
    return 0
  fi
  printf 'status=skip\noid=%s\n' "$source_oid" >>"$GITHUB_OUTPUT"
  exit 0
}

clone_branch () {
  local attempt
  for attempt in 1 2 3
  do
    if git clone --depth 1 --single-branch --branch "$1" "$2" "$3"
    then
      # A deleted branch can otherwise resolve to a same-named tag.
      test "$(git -C "$3" symbolic-ref HEAD)" = "refs/heads/$1"
      return 0
    fi
    sleep "$attempt"
  done
  return 1
}

# Retry a moving target from a fresh snapshot, before any commits.
for attempt in 1 2 3
do
  source_oid=$(lookup "$upstream" "$ref")
  if test -z "$source_oid"
  then
    echo "Missing upstream $ref" >&2
    exit 1
  fi
  printf '%s\t%s\n' "$source_oid" "$ref" >footprint.remote
  target_oid=$(lookup "$target" "$pot_ref")
  if test -z "$target_oid"
  then
    git init --initial-branch "pot/$BRANCH" pot-changes
    git -C pot-changes remote add origin "$target"
  else
    url="https://raw.githubusercontent.com/$GITHUB_REPOSITORY/$target_oid/.latest-footprint"
    if ! code=$(curl -sS -o footprint.last -w '%{http_code}' "$url")
    then
      sleep "$attempt"
      continue
    fi
    case "$code" in
      200)
        if cmp -s footprint.remote footprint.last
        then
          skip_if_current
          continue
        fi ;;
      404) ;; # Verify absence in the commit itself.
      *) echo "HTTP $code reading $url" >&2; sleep "$attempt"; continue ;;
    esac

    clone_branch "pot/$BRANCH" "$target" pot-changes
    head=$(git -C pot-changes rev-parse HEAD)
    if test "$head" != "$target_oid"
    then
      rm -rf pot-changes
      continue
    fi
    if cmp -s footprint.remote pot-changes/.latest-footprint
    then
      skip_if_current
      rm -rf pot-changes
      continue
    fi
  fi

  clone_branch "$BRANCH" "$upstream" git
  source_oid=$(git -C git rev-parse HEAD)
  printf '%s\t%s\n' "$source_oid" "$ref" >footprint.remote
  if cmp -s footprint.remote pot-changes/.latest-footprint
  then
    skip_if_current
    rm -rf pot-changes git
    continue
  fi
  printf 'status=no\noid=%s\n' "$source_oid" >>"$GITHUB_OUTPUT"
  exit 0
done
echo "Unable to obtain a stable snapshot of $pot_ref" >&2
exit 1
