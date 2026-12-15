#!/usr/bin/env bash
set -eo pipefail

check_gettext () {
  local tool
  for tool in xgettext msgcat msgfmt msgmerge
  do
    "${1-}$tool" --version >/dev/null || return 1
  done
}
if check_gettext
then
  exit 0
fi

# Reuse the runner's index and avoid system installation hooks.
dir=$(mktemp -d "$RUNNER_TEMP/gettext.XXXXXX")
cd "$dir"
updated=false
downloaded=true
if ! apt-get download gettext
then
  sudo apt-get update -q
  updated=true
  apt-get download gettext || downloaded=false
fi
if $downloaded &&
   dpkg-deb -x gettext_*.deb "$dir" &&
   multiarch=$(dpkg-architecture -qDEB_HOST_MULTIARCH)
then
  bin="$dir/usr/bin"
  lib="$dir/usr/lib/$multiarch${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  if LD_LIBRARY_PATH="$lib" check_gettext "$bin/"
  then
    # We unpacked gettext under RUNNER_TEMP without installing it system-wide.
    # For later steps in this job, GitHub Actions prepends the binary directory
    # to PATH via GITHUB_PATH and sets LD_LIBRARY_PATH via GITHUB_ENV so the
    # dynamic linker can find the unpacked shared libraries.
    echo "$bin" >> "$GITHUB_PATH"
    echo "LD_LIBRARY_PATH=$lib" >> "$GITHUB_ENV"
    exit 0
  fi
fi

if ! $updated
then
  sudo apt-get update -q
fi
sudo apt-get install -q -y gettext
check_gettext
