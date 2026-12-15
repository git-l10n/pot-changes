[![Build status](https://github.com/git-l10n/pot-changes/actions/workflows/git-pot.yml/badge.svg)](https://github.com/git-l10n/pot-changes/actions/workflows/git-pot.yml)

CI workflows for po/git.pot
===========================

The [workflow](.github/workflows/git-pot.yml) checks [git/git](https://github.com/git/git)
hourly at minute 51, on pushes to `main` and on manual dispatch.
Each branch has a separate 15-minute job. Runs for the same target branch
are serialized across triggers. Find `po/git.pot` in the matching branch.

 * [pot/master](../../tree/pot/master)
 * [pot/next](../../tree/pot/next)
 * [pot/seen](../../tree/pot/seen)

Each branch records the source commit used for generation in `.latest-footprint`.
A matching commit skips the build. The first publication initializes the POT.
Later runs ignore header and source location changes and update the
footprint even when messages are unchanged. Message changes, including reordering,
append a section to `YYYY-MM-DD.diff` on the target branch.

Whenever an update is ready to commit, the workflow checks the dates in
tracked daily report names at the branch root. If any report is more than
three calendar months old, it moves all reports at least two months old
to `YYYY/YYYY-MM-DD.diff` in the same commit. A missing day at month end
uses the last day of that month. For example, on December 15 a report
before September 15 triggers archiving through October 15 inclusive.
Skipped runs leave reports alone. An archive path collision blocks the
push and preserves both files.

### Reading the run summary

Each job reports publication and `check-po` separately. Only a successful
push counts as published. If the push response was lost, retrying checks
the remote footprint first. A dash means an unknown OID or no confirmed
report for this run. Only changed messages trigger `check-po`.

After input, configuration documentation and helper version checks,
exit 255 with nonblank diagnostics allows publication with a warning.
The report includes the diagnostics and `结果不确定（check-po 255）`.
Inspect these reports because 255 can also indicate a tool error.
Empty or whitespace-only diagnostics on 255 and all other nonzero
check exits block publication.

### Configuration and trust

* Set the repository variable `GIT_PO_HELPER_VERSION` to a release tag
  such as `v0.11.2` to pin the helper. An empty value selects the latest
  release. The workflow verifies the matching release checksum.
* The job grants `GITHUB_TOKEN` only `contents: read` to check out
  `.github/scripts/` at the triggering commit with depth 1. Checkout
  does not persist credentials. The [preparation script](.github/scripts/prepare-pot.sh)
  reads `git/git` and `pot/*` anonymously. A matching HTTP footprint
  skips both clones once the target is confirmed.
  Even a hit pays for the scripts checkout. Its transfer size and
  effect on elapsed time for hits and updates are still unmeasured.
* Configure the `PUSH_TOKEN` secret for `togtig` with
  contents write access and permission to push to `pot/*` under branch
  rules. Only the push step receives it. It uses a temporary Git
  askpass script and removes it on exit.
* Build and push share a single job per branch. Trust the workflow
  maintainers, runner image, upstream builds, installers and release
  sources. A compromised release could replace its checksum too.
  Earlier steps can change PATH, Git configuration or running processes
  before credentials arrive. Never run untrusted PRs here. Stop publishing
  and reassess isolation if these assumptions change.

### Workflow scripts

Run from the workspace root, the [Bash scripts](.github/scripts/) split
the job into preparation (`prepare-pot.sh`, `prepare-target.sh`),
tool installation (`install-gettext.sh`, `install-git-po-helper.sh`),
POT generation (`generate-pot.sh`), local reporting and commit
(`commit-pot.sh`), push (`publish-pot.sh`) and reporting the job result
(`summary.sh`). The commit step runs `archive-diffs.py` with Python 3
and reports the archived count after a successful push.
The workflow writes a short fallback summary if checkout
fails or the summary script is unavailable. A missing script after a
successful checkout fails the job even if the push succeeded.

### Running the tests

The [Tests workflow](.github/workflows/test.yml) runs `make check` on
Ubuntu for pushes outside `pot/*`, pull requests targeting `main`, and
manual runs. It also checks whitespace in the latest commit or the
full PR diff. It has read-only access and does not publish POT files.

Run `make` or `make help` to list the available targets.
Run `make check` from the repository root with Make, Git,
Bash, Python 3.7+, Ruby with Minitest, actionlint, ShellCheck and Ruff installed.
CI uses Ruff 0.8.2. To use the same version locally, run
`pipx install ruff==0.8.2` or set `RUFF` to the path of an existing binary.
Ruff checks Python code and formatting without rewriting files or caching results.

```sh
make lint                       # Workflows, whitespace, Bash, ShellCheck, Ruff and Ruby syntax
make test                       # All Minitest suites
ruby test/test_prepare_pot.rb   # Snapshot selection, retries and footprint checks
ruby test/test_pipeline.rb      # Cross-step scenarios
```

The tests run scripts directly with Bash, exercise the inline summary
dispatcher from the workflow, use temporary local repositories and stub external services.
They require no GitHub credentials. Run any `test/test_*.rb` file on its own
with Ruby. The script suites include direct checks and job-level regressions.
`test/test_workflow.rb` checks the YAML structure and `test/test_summary.rb`
covers summary dispatch and fallback.
