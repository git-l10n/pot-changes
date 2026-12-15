#!/usr/bin/env bash
set -eo pipefail

releases=https://github.com/git-l10n/git-po-helper/releases
tag="$GIT_PO_HELPER_VERSION"
if test -z "$tag"
then
  release_url=$(curl --fail --silent --show-error --head --location \
    --retry 3 --output /dev/null --write-out '%{url_effective}' \
    "$releases/latest")
  tag=${release_url#"$releases/tag/"}
fi
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
then
  echo 'Expected a git-po-helper release tag (vMAJOR.MINOR.PATCH)' >&2
  exit 1
fi

arch=$(dpkg --print-architecture)
asset="git-po-helper-linux-$arch"
url="$releases/download/$tag"
echo "Installing $asset from release $tag"
install_dir=$(mktemp -d "$RUNNER_TEMP/git-po-helper.XXXXXXXX")
cd "$install_dir"
curl --fail --fail-early --silent --show-error --location --retry 3 \
  --remote-name "$url/$asset" --remote-name "$url/$asset.sha256"
# Reject checksums that only verify an unrelated file.
checksum=$(cat "$asset.sha256")
if [[ ! "$checksum" =~ ^[[:xdigit:]]{64}" "[\ *]"$asset"$ ]]
then
  echo "Invalid checksum file for $asset" >&2
  exit 1
fi
sha256sum --check --strict "$asset.sha256"
chmod +x "$asset"
mv "$asset" git-po-helper
./git-po-helper version
# git-po-helper lives under RUNNER_TEMP. GitHub Actions prepends this
# directory to PATH via GITHUB_PATH so later steps in this job can run
# git-po-helper by name.
printf '%s\n' "$install_dir" >>"$GITHUB_PATH"
