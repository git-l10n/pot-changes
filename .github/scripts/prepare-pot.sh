#!/usr/bin/env bash
set -eo pipefail

readonly upstream=https://github.com/git/git.git
readonly target="https://github.com/$GITHUB_REPOSITORY"
readonly ref="refs/heads/$BRANCH"
readonly pot_ref="refs/heads/pot/$BRANCH"
readonly max_attempts=3 max_snapshots=3

log () {
  printf '[%s] %s\n' "$BRANCH" "$*" >&2
}

network_retry () {
  local attempt=$1 operation=$2 reason=$3
  if ((attempt == max_attempts))
  then
    log "$operation failed ($reason), exhausted $max_attempts attempts"
    return 1
  fi
  log "$operation failed ($reason), network retry $((attempt + 1))/$max_attempts"
  sleep "$attempt"
}

# $1 is clone or ls-remote, followed by the Git arguments. For clone,
# the last argument must be a new git or pot-changes directory in $work.
# Discard partial output before retrying.
retry_git () {
  local -r operation="$1"
  local attempt rc output destination=
  case "$operation" in
    ls-remote) ;;
    clone)
      destination=${!#}
      case "$destination" in
        git|pot-changes) ;;
        *)
          log "Invalid clone destination: $destination"
          return 1 ;;
      esac
      if [[ -z $work || $PWD != "$work" ]]
      then
        log "Refusing clone outside temporary workspace"
        return 1
      fi
      # Only remove partial clones created by this invocation.
      if [[ -e $destination || -L $destination ]]
      then
        log "Clone destination already exists: $destination"
        return 1
      fi ;;
    *)
      log "Unsupported Git operation: $operation"
      return 1 ;;
  esac

  for ((attempt=1; attempt<=max_attempts; attempt++))
  do
    if output=$(GIT_HTTP_LOW_SPEED_LIMIT=1024 GIT_HTTP_LOW_SPEED_TIME=60 git "$@" 2>/dev/null)
    then
      printf '%s' "$output"
      return
    else
      rc=$?
    fi
    if [[ $operation == clone && -n $destination ]]
    then
      rm -rf -- "$destination" || return 1
    fi
    if ((rc != 128))
    then
      if [[ $operation != ls-remote || $rc != 2 ]]; then log "$operation ${!#} failed (Git exit $rc)"; fi
      return "$rc"
    fi
    network_retry "$attempt" "$operation ${!#}" "Git exit $rc" || return "$rc"
  done
}

# ls-remote also matches at slash boundaries. A suffix alone is a miss.
exact_ref_oid () {
  local line oid name found=
  while IFS= read -r line
  do
    oid=${line%%$'\t'*}
    name=${line#*$'\t'}
    [[ $oid =~ ^[0-9a-f]{40}$ ]] || return 1
    if [[ $name == "$1" ]]
    then
      [[ -z $found ]] || return 1
      found=$oid
    else
      [[ $name == refs/*/"$1" ]] && git check-ref-format "$name" || return 1
    fi
  done
  printf '%s' "$found"
}

lookup_ref () {
  local lines rc
  if lines=$(retry_git ls-remote --exit-code "$1" "$2")
  then
    exact_ref_oid "$2" <<<"$lines" && return
    echo "Invalid ls-remote response for $2" >&2
    return 1
  else
    rc=$?
    [[ $rc == 2 ]]
  fi
}

clone_branch () {
  local actual_ref oid
  retry_git clone --depth 1 --single-branch --branch "$1" "$2" "$3" >&2 || return 1
  # A deleted branch can otherwise resolve to a same-named tag.
  actual_ref=$(git -C "$3" symbolic-ref HEAD) || return 1
  [[ $actual_ref == "refs/heads/$1" ]] || return 1
  oid=$(git -C "$3" rev-parse HEAD) || return 1
  [[ $oid =~ ^[0-9a-f]{40}$ ]] || return 1
  echo "$oid"
}

download_record () {
  local url="https://raw.githubusercontent.com/$GITHUB_REPOSITORY/$1/.latest-footprint"
  local attempt code reason
  for ((attempt=1; attempt<=max_attempts; attempt++))
  do
    if code=$(curl -q -s --connect-timeout 10 --max-time 30 --retry 0 \
      -o footprint.last -w '%{http_code}' "$url")
    then
      case "$code" in
        200|404) echo "$code"; return ;;
        429|5[0-9][0-9]) reason="HTTP $code" ;;
        *) log "download footprint failed (HTTP $code)"; return 1 ;;
      esac
    else
      reason="curl exit $?"
    fi
    rm -f footprint.last || return 1
    network_retry "$attempt" "download footprint" "$reason" || return 1
  done
}

write_record () {
  printf '%s\t%s\n' "$1" "$ref" >footprint.remote
}

# A missing tree entry is a normal miss, but a missing HTTP 200 body is not.
footprint_matches () {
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

footprint_decision () {
  if footprint_matches "$1"
  then
    echo hit
  elif [[ $? == 1 ]]
  then
    echo generate
  else
    return 1
  fi
}

# Return a decision on stdout, reserving nonzero status for errors.
prepare_target () {
  local head code decision
  if [[ -z $1 ]]
  then
    git init --initial-branch "pot/$BRANCH" pot-changes >&2 || return 1
    git -C pot-changes remote add origin "$target" >&2 || return 1
    echo generate
    return
  fi

  code=$(download_record "$1") || return 1
  if [[ $code == 200 ]]
  then
    decision=$(footprint_decision footprint.last) || return 1
    if [[ $decision == hit ]]; then echo hit; return; fi
  fi

  head=$(clone_branch "pot/$BRANCH" "$target" pot-changes) || return 1
  if [[ $head != "$1" ]]
  then
    log "target moved during clone: $1 -> $head"
    echo moved
  else
    footprint_decision pot-changes/.latest-footprint
  fi
}

prepare_source () {
  local head
  head=$(clone_branch "$BRANCH" "$upstream" git) || return 1
  write_record "$head" || return 1
  echo "$head"
}

target_unchanged () {
  local current
  current=$(lookup_ref "$target" "$pot_ref") || return 2
  if [[ $current != "$1" ]]
  then
    log "target moved before skip: $1 -> ${current:-missing}"
    return 1
  fi
}

prepare_snapshot () {
  local source_oid target_oid decision
  source_oid=$(lookup_ref "$upstream" "$ref") || return 1
  if [[ -z $source_oid ]]; then echo "Missing upstream $ref" >&2; return 1; fi
  write_record "$source_oid" || return 1
  target_oid=$(lookup_ref "$target" "$pot_ref") || return 1
  log "snapshot $1/$max_snapshots source=$source_oid target=${target_oid:-missing}"
  decision=$(prepare_target "$target_oid") || return 1

  if [[ $decision == generate ]]
  then
    source_oid=$(prepare_source) || return 1
    decision=$(footprint_decision pot-changes/.latest-footprint) || return 1
  fi
  if [[ $decision == hit ]]
  then
    if target_unchanged "$target_oid"
    then
      log "skip $source_oid: matching footprint at $target_oid"
      decision=skip
    elif [[ $? == 1 ]]
    then
      decision=moved
    else
      return 1
    fi
  fi
  printf '%s\t%s\n' "$decision" "$source_oid"
}

create_workspace () {
  local path
  for path in git pot-changes footprint.remote
  do
    if [[ -e $path || -L $path ]]; then echo "Already exists: $path" >&2; return 1; fi
  done
  mktemp -d "$PWD/.prepare-pot.XXXXXXXX"
}

clean_snapshot () {
  rm -rf git pot-changes footprint.remote footprint.last
}

main () {
  local round result decision source_oid status
  work=$(create_workspace) || return 1
  trap 'rm -rf -- "$work"' EXIT
  cd "$work" || return 1

  for ((round=1; round<=max_snapshots; round++))
  do
    result=$(prepare_snapshot "$round") || return 1
    decision=${result%%$'\t'*}
    source_oid=${result#*$'\t'}
    if [[ ! $source_oid =~ ^[0-9a-f]{40}$ ]]
    then
      log "invalid snapshot OID"
      return 1
    fi

    case "$decision" in
      generate)
        log "generate for $source_oid: no matching footprint"
        mv git pot-changes footprint.remote .. || return 1
        status=no ;;
      skip) status=skip ;;
      moved)
        if ((round == max_snapshots)); then break; fi
        log "snapshot retry $((round + 1))/$max_snapshots after target movement"
        clean_snapshot || return 1
        continue ;;
      *) log "invalid snapshot decision"; return 1 ;;
    esac
    printf 'status=%s\noid=%s\n' "$status" "$source_oid" >>"$GITHUB_OUTPUT"
    return
  done
  echo "Unable to obtain a stable snapshot of $pot_ref" >&2
  return 1
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main; fi
