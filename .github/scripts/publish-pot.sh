#!/usr/bin/env bash
set -eo pipefail

set +x
: "${PUSH_TOKEN:?Missing PUSH_TOKEN}"
cd pot-changes
askpass=$(mktemp "$RUNNER_TEMP/askpass.XXXXXXXX")
trap 'rm -f "$askpass"' EXIT
cat >"$askpass" <<'EOF'
#!/bin/sh
case "$1" in
  "Username for 'https://github.com': "*) printf '%s\n' "$LOGIN_NAME" ;;
  "Password for 'https://$LOGIN_NAME@github.com': "*) printf '%s\n' "$PUSH_TOKEN" ;;
  *) exit 1 ;;
esac
EOF
chmod 700 "$askpass"
LC_ALL=C GIT_ASKPASS="$askpass" GIT_TERMINAL_PROMPT=0 \
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0='' \
  git push "https://github.com/$GITHUB_REPOSITORY" "HEAD:refs/heads/pot/$BRANCH"
printf >&2 "\n%s\n" "${report_msg:-}"
