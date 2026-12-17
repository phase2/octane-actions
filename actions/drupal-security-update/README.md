# Drupal Security Update Action

Automatically update Drupal Composer dependencies with security vulnerabilities using Claude AI.

## Features

- Runs `composer audit` to detect security vulnerabilities
- Only triggers updates when vulnerabilities are found
- Uses Claude AI to intelligently handle updates, including:
  - Updating vulnerable packages
  - Resolving patch conflicts by searching drupal.org issue queues
  - Rerolling local patches when needed
- Creates a PR with detailed description of changes
- Optionally deduplicates PRs by closing stale security update PRs before creating a new one (defaults to deduplication)
- Optionally sends Slack notification that an update is available
- Optionally targets the next hotfix branch, creating it from the release in production (the `production` branch, or the latest release tag) only when there is an update to ship

## Usage

Note usage examples demonstrate use of Phase2 organization level secrets for anthropic_api_key
and slack_bot_token.

You should not need to configure a project-level secret for these items for projects in the
Phase2 organization.

```yaml
name: Drupal Security Update Action

on:
  workflow_dispatch:
  repository_dispatch:
    types: [drupal-security-update-dispatch]

jobs:
  security-update:
    runs-on: self-hosted
    container:
      image: ghcr.io/phase2/docker-cli:php8.3
      options: --user 1000
    permissions:
      contents: write
      pull-requests: write
      issues: write
    steps:
      - uses: actions/checkout@v4
        with:
          token: ${{ secrets.GITHUB_TOKEN }}
          persist-credentials: false
      - name: Drupal Security Update
        uses: phase2/octane-actions/actions/drupal-security-update@main
        with:
          anthropic_api_key: ${{ secrets.ANTHROPIC_DRUPAL_SECURITY_UPDATES_API_KEY }}
```

## Inputs

| Input | Description | Required | Default |
| --- | --- | --- | --- |
| `anthropic_api_key` | Anthropic API key for Claude | Yes | - |
| `github_token` | GitHub token for creating branches and PRs | No | `github.token` |
| `working_directory` | Directory containing composer.json | No | `.` |
| `base_branch` | Base branch for the PR. Ignored when `create_hotfix_branch` is `true`. | No | `main` |
| `create_hotfix_branch` | If `true`, target the next hotfix branch instead of `base_branch`, creating it on demand. See [Example: Security fixes on the next hotfix branch](#example-security-fixes-on-the-next-hotfix-branch). | No | `false` |
| `hotfix_branch_prefix` | Prefix for the hotfix branch name | No | `hotfix/` |
| `production_branch` | Branch that holds exactly what production runs. With `create_hotfix_branch`, the hotfix is named from the release tag on its tip; when it doesn't exist, the latest release tag is used. `''` always uses the latest tag | No | `production` |
| `release_tag_pattern` | Bash regular expression a production release tag must match, with three capture groups for the numeric version parts | No | `^(20[0-9][0-9])\.([0-9]+)\.([0-9]+)$` |
| `dry_run` | Check for vulnerabilities without creating PR | No | `false` |
| `branch_prefix` | Prefix for the created branch name | No | `issue/` |
| `pr_reviewers` | Comma-separated list of GitHub usernames to request review from | No | - |
| `pr_label` | Label applied to PRs for deduplication. Set to empty string to disable labeling. | No | `drupal-security-update` |
| `deduplicate_prs` | If true, close existing open PRs with the same label before creating a new one. Requires pr_label not be disabled. | No | `true` |
| `slack_bot_token` | Slack bot OAuth token for posting notifications | No | - |
| `slack_channel_id` | Slack channel ID to post notification when PR is created | No | - |
| `slack_errors` | If true, fail the workflow when Slack notification fails | No | `false` |
| `package_wait_seconds` | Seconds to wait and retry if a fixed package version is not yet published | No | `300` |
| `pr_body_footer` | Markdown appended verbatim to the end of the generated PR description. See [Example: Explaining caller-specific CI behaviour](#example-explaining-caller-specific-ci-behaviour). | No | - |

## Outputs

| Output | Description |
| --- | --- |
| `has_vulnerabilities` | Whether security vulnerabilities were found |
| `pr_url` | URL of the created pull request (if any) |
| `vulnerabilities_found` | Number of vulnerabilities found |
| `pr_action` | Action taken for PR (`create` or `supersede`) |
| `superseded_pr` | PR number(s) that were superseded (comma-separated if multiple) |
| `base_branch_used` | Branch the PR targets: `base_branch`, or the hotfix branch when `create_hotfix_branch` is `true` |
| `release_tag` | Release tag the hotfix branch is cut from (empty unless `create_hotfix_branch` is `true`) |
| `hotfix_branch_created` | `true` if this run created the hotfix branch; `false` if it reused one or created none |

## Example: Dry Run Check

```yaml
- name: Check for vulnerabilities
  id: check
  uses: phase2/octane-actions/actions/drupal-security-update@main
  with:
    anthropic_api_key: ${{ secrets.ANTHROPIC_DRUPAL_SECURITY_UPDATES_API_KEY }}
    dry_run: 'true'

- name: Report
  if: steps.check.outputs.has_vulnerabilities == 'true'
  run: echo "Found ${{ steps.check.outputs.vulnerabilities_found }} vulnerabilities"
```

## Example: With Custom Branch Prefix and PR Reviewers

```yaml
- name: Drupal Security Update
  uses: phase2/octane-actions/actions/drupal-security-update@main
  with:
    anthropic_api_key: ${{ secrets.ANTHROPIC_DRUPAL_SECURITY_UPDATES_API_KEY }}
    branch_prefix: 'security/'
    pr_reviewers: 'octocat,hubot'
```

This example:
- Creates branches with the prefix `security/` (e.g., `security/autoupdate-202601311200`)
- Requests review from users `octocat` and `hubot`

> **Downstream contract on the branch name.** The prefix is safe to change, but
> the `autoupdate-` segment is not just cosmetic: `phase2/octane-ci` matches it
> in its Devcloud CI build to decide whether to guard the build against a
> Drupal config export this action cannot perform (it has Composer but no
> containers, so it can never run `drush updb` or `drush cex`). Renaming that
> segment disables that guard with no error on either side. If it ever has to
> change, change `AUTOUPDATE_BRANCH_PATTERN` in octane-ci's Drupal consumers at
> the same time.
>
> Note also that a prefix no downstream repository triggers CI on will silently
> produce PRs that never build. `phase2/octane-ci` projects trigger on
> `issue/**`, which is why `issue/` is the default.

## Example: Explaining caller-specific CI behaviour

`pr_body_footer` is appended to the end of the PR description, after whatever
Claude wrote about the packages. Use it for anything the reviewer needs to know
that is true of the caller's pipeline rather than of the update itself.

```yaml
- name: Drupal Security Update
  uses: phase2/octane-actions/actions/drupal-security-update@main
  with:
    anthropic_api_key: ${{ secrets.ANTHROPIC_DRUPAL_SECURITY_UPDATES_API_KEY }}
    pr_body_footer: |
      ---
      **Note on database updates.** This PR was produced without a container
      suite, so no configuration was exported. If the update carries pending
      database updates, CI will apply them and stop before importing
      configuration rather than reverting what the update hooks wrote.
```

The value is passed through verbatim, and is read from the environment rather
than interpolated into the step's script, so markdown backticks, `$(...)`, and
quotes in the footer are treated as text. Leave it unset to append nothing: the
PR description is then byte for byte what it was before this input existed.

## Example: Security fixes on the next hotfix branch

By default the PR targets `base_branch`. With `create_hotfix_branch: 'true'` the
security fix goes to the next hotfix of the release in production instead, so
it can ship without waiting for the next planned release, and no hotfix branch
(and so no CI environment) has to exist ahead of time.

```yaml
- name: Drupal Security Update
  uses: phase2/octane-actions/actions/drupal-security-update@main
  with:
    anthropic_api_key: ${{ secrets.ANTHROPIC_DRUPAL_SECURITY_UPDATES_API_KEY }}
    create_hotfix_branch: 'true'
    # A GitHub App or PAT token, so the hotfix branch and the PR run CI.
    # See "Which token creates the branch" below.
    github_token: ${{ steps.app-token.outputs.token }}
```

What the action does:

1. Finds the release in production. When `production_branch` (default
   `production`) exists on `origin`, it is the release tag on that branch's
   tip: the Shared Services convention keeps `production` at exactly what
   production runs, fast-forwarded to each release tag at go-live, so a tag
   made anywhere else can't redirect the hotfix. An untagged tip fails the
   step. Without the branch, it is the highest version among the tags that
   match `release_tag_pattern` (numeric comparison, so `2027.10.0` beats
   `2027.9.3`; with the default pattern, `2027.11.0-rc1` is not a release and
   is ignored).
2. Names the hotfix branch from it: tag `2027.2.0` gives `hotfix/2027.2.1`,
   and tag `2027.2.1` (a hotfix already shipped) gives `hotfix/2027.2.2`. This
   follows the Shared Services release naming (`release/2027.2.0` deployed and
   tagged `2027.2.0`, hotfix branch `hotfix/2027.2.1`, hotfix tag `2027.2.1`).
3. Checks out the code the fix must be made against: the hotfix branch's tip
   if it already exists on `origin`, otherwise the tagged commit. The audit,
   the update and a dry run all see that code, not whatever branch the caller
   checked out. Nothing is created on the remote yet.
4. Only if vulnerabilities were found, this is not a dry run, and the update
   changed files: creates the hotfix branch from the tag (if it did not
   exist), then opens the PR against it.

If no tag matches `release_tag_pattern` (or none is on `production`'s tip), the step fails rather than falling
back to `base_branch`. A project that opted in wants its security fixes on a
hotfix; a missing or misnamed tag is a configuration problem to fix, not a
reason to send the fix to the next planned release unannounced.

Projects whose tags are named differently set `release_tag_pattern`. For tags
like `release-v2.110.0-1e2cb8980`:

```yaml
    create_hotfix_branch: 'true'
    release_tag_pattern: '^release-v([0-9]+)\.([0-9]+)\.([0-9]+)-'
```

which gives `hotfix/2.110.1`. The pattern must match only tags cut when a
release reaches production: the highest match is taken to be what production
runs.

### Which token creates the branch

Events caused by the default `GITHUB_TOKEN` (`github.token`, the default of
`github_token`) do not start new workflow runs. A hotfix branch created with it
gets no `push` CI and no environment, and a PR opened with it gets no
`pull_request` checks. The action creates the hotfix branch through the GitHub
API with `github_token` (not with the checkout's credentials), and
`peter-evans/create-pull-request` pushes the PR branch and opens the PR with
the same token, so one GitHub App installation token or PAT in `github_token`
covers all three. With the default token the branch and the PR are still
created, but CI on them has to be started by hand (for example by pushing a
commit to the PR branch).

GitHub Apps that receive webhooks, such as CodeRabbit, are not affected by
that rule, but they apply their own branch filters. CodeRabbit auto-reviews a
PR only if its base matches its configuration; if the project's
`.coderabbit.yaml` sets `reviews.auto_review.base_branches`, add the hotfix
branches to it (e.g. `hotfix/.*`).

### Jira

The action does not touch Jira. For SOC 2 change traceability (Shared Services
standard B7), the hotfix still needs its Jira fix version, `Release 2027.2.1`
for branch `hotfix/2027.2.1`, created and set on the security ticket by a
person, as for any other hotfix.

### Deduplication

Superseding (`deduplicate_prs`) looks at open security PRs against the same
base branch. Once production moves to a new release, the next security PR
targets the new release's hotfix branch, so an unmerged PR against the old
hotfix branch stays open; close it by hand.

## Example: With Slack Notification

```yaml
- name: Drupal Security Update
  uses: phase2/octane-actions/actions/drupal-security-update@main
  with:
    anthropic_api_key: ${{ secrets.ANTHROPIC_DRUPAL_SECURITY_UPDATES_API_KEY }}
    slack_bot_token: ${{ vars.SLACK_DRUPAL_SECURITY_UPDATES_BOT_TOKEN }}
    slack_channel_id: ${{ secrets.SLACK_CHANNEL_ID }}
```

This example posts a Slack notification when a PR is created.

## Tests

`actions/drupal-security-update/test-pr-body.sh` covers the PR-body assembly in
the `Prepare PR metadata` step: footer append, the guaranteed trailing newline,
verbatim (non-executing) treatment of a hostile footer, and the `autoupdate-`
branch token. It extracts the shipped `run:` block out of `action.yml` rather
than re-implementing it, so it fails if that step drifts.

```bash
bash actions/drupal-security-update/test-pr-body.sh
```

Needs only `bash` and `ruby`. No network, no credentials, no side effects
outside a temp directory.

`actions/drupal-security-update/test-hotfix-branch.sh` covers
`create_hotfix_branch`: the release tag on `production`'s tip (and the failure when it has none), tag selection and version ordering without the branch, annotated tags,
the hotfix branch name, reuse of an existing branch, the failure when no tag
matches, and creating the branch only when the update changed files (the API
call is stubbed). It runs both steps' `run:` blocks against a scratch `origin`
repository built in a temp directory.

```bash
bash actions/drupal-security-update/test-hotfix-branch.sh
```

Needs `bash`, `git`, `ruby` and `jq`. No network, no credentials.

Both run in CI from `.github/workflows/static-tests.yml`, on every pull request
and on pushes to `main`. That is a separate workflow from `test.yml` on
purpose: `test.yml`'s jobs consume `phase2/octane-actions/actions/*@develop` in
order to exercise the published ref, so they fire only on pushes to `develop`
and `renovate/**`. A test that reads the checked-out tree would never run
there, because `develop` has been dormant since 2024 while pull requests target
`main`.

## Requirements

- PHP and Composer must be installed in the runner environment
- `jq` must be installed in the runner environment (used to parse audit output)
- With `create_hotfix_branch`, `git` and `curl` must be installed, and the repository must be checked out from `origin` (any depth; the action fetches what it needs)
- The repository must have a `composer.json` file
- GitHub token must have the following permissions:
  - `contents: write` — creating branches, commits, and deleting branches during deduplication
  - `pull-requests: write` — creating and closing PRs, assigning reviewers
  - `issues: write` — applying labels to PRs (GitHub treats PRs as issues for labeling)

## How It Works

1. With `create_hotfix_branch`, resolves the next hotfix branch and checks out the release's code (see above)
2. Runs `composer audit --format=json` to check for security vulnerabilities
3. If vulnerabilities are found:
   - Creates a new branch (using configured prefix, e.g., `issue/autoupdate-YYYYMMDDHHMM`)
   - Invokes Claude AI to perform the updates
   - Claude updates vulnerable packages and handles any patch conflicts
   - With `create_hotfix_branch`, creates the hotfix branch if it does not exist yet
   - Commits changes and creates a pull request against `base_branch` or the hotfix branch (labeled for future deduplication)
   - Requests review from specified users (if configured)
   - Closes any existing open PRs with the same label (if deduplication is enabled)
   - Sends a Slack notification (if configured)
