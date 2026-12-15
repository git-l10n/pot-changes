#!/usr/bin/env bash
set -eo pipefail

cd pot-changes
git config user.name "$AUTHOR_NAME"
git config user.email "$AUTHOR_EMAIL"
mkdir -p po
if test ! -f README.md
then
  {
    echo "[![Build status](https://github.com/$GITHUB_REPOSITORY/actions/workflows/git-pot.yml/badge.svg)](https://github.com/$GITHUB_REPOSITORY/actions/workflows/git-pot.yml)"
    echo
    echo "# Changes of \"po/git.pot\" in the $BRANCH branch"
    echo
    echo "This branch will be updated regularly by a robot. See:"
    echo
    echo " - \`po/git.pot\`: generated from the corresponding branch of the git.git repository."
    echo " - \`<YYYY-mm-dd>.diff\`: changes of \"po/git.pot\" since last update."
    echo " - \`<YYYY>/<YYYY-mm-dd>.diff\`: older reports archived by year."
  } >README.md
  git add README.md
  git commit -m "doc: add README"
fi
