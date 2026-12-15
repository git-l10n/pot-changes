#!/usr/bin/env bash
set -eo pipefail

readonly upstream=https://github.com/git/git.git
readonly target="https://github.com/$GITHUB_REPOSITORY"
readonly ref="refs/heads/$BRANCH"
readonly pot_ref="refs/heads/pot/$BRANCH"
readonly max_attempts=3 max_snapshots=3

# $* is the message to prefix with $BRANCH and write to stderr.
log () {
  printf '[%s] %s\n' "$BRANCH" "$*" >&2
}

# $1 is the failed attempt number (starting at 1).
# $2 is the operation, e.g. "ls-remote refs/heads/master" or "download footprint".
# $3 is the failure reason, e.g. "Git exit 128" or "HTTP 503", respectively.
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
      # Pass ls-remote's no-match status (2) to lookup_ref without logging an error.
      if [[ $operation != ls-remote || $rc != 2 ]]; then log "$operation ${!#} failed (Git exit $rc)"; fi
      return "$rc"
    fi
    network_retry "$attempt" "$operation ${!#}" "Git exit $rc" || return "$rc"
  done
}

# $1 is the full ref name to find in the ls-remote output on stdin.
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

# $1 is the remote URL and $2 the full ref name, including refs/heads/.
lookup_ref () {
  local lines rc
  if lines=$(retry_git ls-remote --exit-code "$1" "$2")
  then
    exact_ref_oid "$2" <<<"$lines" && return
    echo "Invalid ls-remote response for $2" >&2
    return 1
  else
    rc=$?
    # git ls-remote --exit-code returns 2 when no refs match.
    # This test returns success with no OID for that case and fails otherwise.
    [[ $rc == 2 ]]
  fi
}

# $1 is the branch name without refs/heads/, $2 the remote URL,
# and $3 the destination directory for the shallow clone.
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

# $1 is the target commit OID from which to download .latest-footprint.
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

# $1 is the upstream commit OID to record alongside $ref in footprint.remote.
write_record () {
  printf '%s\t%s\n' "$1" "$ref" >footprint.remote
}

# $1 is the path to compare with footprint.remote.
# $2 is required for an HTTP 200 download or optional for a tree entry.
# Return 0 for a match, 1 for a mismatch or missing optional file,
# and >1 for errors.
footprint_matches () {
  local rc
  case "$2" in
    required|optional) ;;
    *) echo "Invalid footprint policy: $2" >&2; return 2 ;;
  esac
  if [[ -L $1 ]]
  then
    echo "Refusing symbolic link: $1" >&2
  elif [[ ! -e $1 ]]
  then
    # optional: return 1 so footprint_decision treats the missing entry as a miss.
    # required: report the missing download and fall through to return 2 (error).
    if [[ $2 == optional ]]; then return 1; fi
    echo "Missing required footprint: $1" >&2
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

# $1 is the footprint path and $2 is its missing-file policy (required or optional).
footprint_decision () {
  if footprint_matches "$1" "$2"
  then
    echo hit
  elif [[ $? == 1 ]]
  then
    echo generate
  else
    return 1
  fi
}

# $1 is the target branch tip OID, or empty if the branch is missing.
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
    decision=$(footprint_decision footprint.last required) || return 1
    if [[ $decision == hit ]]; then echo hit; return; fi
  fi

  head=$(clone_branch "pot/$BRANCH" "$target" pot-changes) || return 1
  if [[ $head != "$1" ]]
  then
    log "target moved during clone: $1 -> $head"
    echo moved
  else
    footprint_decision pot-changes/.latest-footprint optional
  fi
}

# No arguments. Clone $BRANCH from $upstream and record its actual HEAD.
prepare_source () {
  local head
  head=$(clone_branch "$BRANCH" "$upstream" git) || return 1
  write_record "$head" || return 1
  echo "$head"
}

# $1 is the target tip OID observed at the start of this snapshot.
target_unchanged () {
  local current
  current=$(lookup_ref "$target" "$pot_ref") || return 2
  if [[ $current != "$1" ]]
  then
    log "target moved before skip: $1 -> ${current:-missing}"
    return 1
  fi
}

# $1 is the snapshot attempt number (starting at 1) for logging.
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
    decision=$(footprint_decision pot-changes/.latest-footprint optional) || return 1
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

# No arguments. Create a temporary directory under $PWD and print its path.
create_workspace () {
  local path
  for path in git pot-changes footprint.remote
  do
    if [[ -e $path || -L $path ]]; then echo "Already exists: $path" >&2; return 1; fi
  done
  mktemp -d "$PWD/.prepare-pot.XXXXXXXX"
}

# No arguments. Run inside the temporary workspace to discard this snapshot.
clean_snapshot () {
  rm -rf git pot-changes footprint.remote footprint.last
}

# No arguments. Read BRANCH and GITHUB_REPOSITORY from the environment
# and append the step outputs to the file named by GITHUB_OUTPUT.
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
