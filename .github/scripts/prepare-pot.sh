#!/usr/bin/env bash
set -eo pipefail

upstream=https://github.com/git/git.git
target="https://github.com/$GITHUB_REPOSITORY"
ref="refs/heads/$BRANCH"
pot_ref="refs/heads/pot/$BRANCH"
readonly max_attempts=3 max_snapshots=3

# Only for ls-remote and clone. Discard partial output before retrying.
retry_git () {
  local attempt rc output destination=$1
  shift
  for ((attempt=1; attempt<=max_attempts; attempt++))
  do
    if output=$(git "$@")
    then
      printf '%s' "$output"
      return
    else
      rc=$?
    fi
    if [[ -n $destination ]]; then rm -rf -- "$destination" || return 1; fi
    if ((rc != 128 || attempt == max_attempts)); then return "$rc"; fi
    sleep "$attempt" || return 1
  done
}

# Map ls-remote's no-match status to an empty OID only here.
lookup () {
  local line oid rc
  if line=$(retry_git "" ls-remote --exit-code "$1" "$2")
  then
    oid=${line%%$'\t'*}
    if [[ $oid =~ ^[0-9a-f]{40}$ && $line == "$oid"$'\t'"$2" ]]
    then
      echo "$oid"
      return
    fi
    echo "Invalid ls-remote response for $2" >&2
    return 1
  else
    rc=$?
    [[ $rc == 2 ]]
  fi
}

clone_branch () {
  local actual_ref oid
  retry_git "$3" clone --depth 1 --single-branch --branch "$1" "$2" "$3" >&2 || return 1
  # A deleted branch can otherwise resolve to a same-named tag.
  actual_ref=$(git -C "$3" symbolic-ref HEAD) || return 1
  [[ $actual_ref == "refs/heads/$1" ]] || return 1
  oid=$(git -C "$3" rev-parse HEAD) || return 1
  [[ $oid =~ ^[0-9a-f]{40}$ ]] || return 1
  echo "$oid"
}

download_record () {
  local url="https://raw.githubusercontent.com/$GITHUB_REPOSITORY/$1/.latest-footprint"
  local attempt code
  for ((attempt=1; attempt<=max_attempts; attempt++))
  do
    if code=$(curl -q -sS -o footprint.last -w '%{http_code}' "$url")
    then
      case "$code" in
        200|404) echo "$code"; return ;;
        429|5[0-9][0-9]) echo "HTTP $code reading $url" >&2 ;;
        *) echo "HTTP $code reading $url" >&2; return 1 ;;
      esac
    fi
    rm -f footprint.last || return 1
    if ((attempt == max_attempts)); then return 1; fi
    sleep "$attempt" || return 1
  done
}

write_record () {
  printf '%s\t%s\n' "$1" "$ref" >footprint.remote
}

# A missing tree entry is a normal miss, but a missing HTTP 200 body is not.
record_matches () {
  local rc
  if [[ -L $1 ]]
  then
    echo "Refusing symbolic link: $1" >&2
  elif [[ ! -e $1 ]]
  then
    if [[ $1 == pot-changes/.latest-footprint ]]; then return 1; fi
    echo "Missing downloaded footprint: $1" >&2
  elif [[ ! -f $1 ]]
  then
    echo "Not a regular file: $1" >&2
  elif cmp -s footprint.remote "$1"
  then
    return 0
  else
    rc=$?
    if ((rc == 1)); then return 1; fi
    echo "Failed to compare footprint.remote with $1 (cmp exit $rc)" >&2
    return "$rc"
  fi
  return 2
}

tree_decision () {
  local rc
  if record_matches pot-changes/.latest-footprint
  then
    echo hit
  else
    rc=$?
    [[ $rc == 1 ]] || return 1
    echo generate
  fi
}

remote_matches () {
  local code
  code=$(download_record "$1") || return 2
  [[ $code == 200 ]] || return 1
  record_matches footprint.last
}

# Return a decision on stdout, reserving nonzero status for errors.
prepare_target () {
  local head rc
  if [[ -z $1 ]]
  then
    git init --initial-branch "pot/$BRANCH" pot-changes >&2 || return 1
    git -C pot-changes remote add origin "$target" || return 1
    echo generate
    return
  fi

  if remote_matches "$1"
  then
    echo hit
    return
  else
    rc=$?
    [[ $rc == 1 ]] || return 1
  fi

  head=$(clone_branch "pot/$BRANCH" "$target" pot-changes) || return 1
  if [[ $head != "$1" ]]
  then
    echo moved
  else
    tree_decision
  fi
}

target_current () {
  local current
  current=$(lookup "$target" "$pot_ref") || return 2
  [[ $current == "$1" ]]
}

report_result () {
  printf 'status=%s\noid=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
}

main () {
  local round source_oid target_oid decision rc path
  for path in git pot-changes footprint.remote
  do
    if [[ -e $path || -L $path ]]; then echo "Already exists: $path" >&2; return 1; fi
  done
  work=$(mktemp -d "$PWD/.prepare-pot.XXXXXXXX")
  trap 'rm -rf -- "$work"' EXIT
  cd "$work"

  for ((round=1; round<=max_snapshots; round++))
  do
    source_oid=$(lookup "$upstream" "$ref")
    if [[ -z $source_oid ]]; then echo "Missing upstream $ref" >&2; return 1; fi
    write_record "$source_oid"
    target_oid=$(lookup "$target" "$pot_ref")
    decision=$(prepare_target "$target_oid")

    if [[ $decision == generate ]]
    then
      source_oid=$(clone_branch "$BRANCH" "$upstream" git)
      write_record "$source_oid"
      decision=$(tree_decision)
    fi

    case "$decision" in
      generate)
        mv git pot-changes footprint.remote ..
        report_result no "$source_oid"
        return ;;
      hit)
        if target_current "$target_oid"
        then
          report_result skip "$source_oid"
          return
        else
          rc=$?
          [[ $rc == 1 ]] || return 1
        fi ;;
      moved) ;;
      *) return 1 ;;
    esac
    rm -rf git pot-changes footprint.remote footprint.last
  done
  echo "Unable to obtain a stable snapshot of $pot_ref" >&2
  return 1
}

main
