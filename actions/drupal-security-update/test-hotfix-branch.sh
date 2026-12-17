#!/usr/bin/env bash
# Regression test for the create_hotfix_branch option: the "Resolve PR base
# branch" step (id resolve-base) and the "Create hotfix branch" step (id
# hotfix-branch).
#
# What this pins down, all of which fails silently if it breaks:
#   * With the option off, the PR base is base_branch and nothing is checked out.
#   * The latest release tag is chosen by numeric version (2027.10.0 beats
#     2027.9.3), tags that do not match the pattern (2027.11.0-rc1) are ignored,
#     and annotated tags resolve to their commit, not the tag object.
#   * The hotfix branch is named <prefix><1>.<2>.<3 + 1>, reused when it already
#     exists on origin, and otherwise left for the create step to make.
#   * The resolve step creates nothing on the remote, and checks out the code
#     the update must be made against.
#   * The create step creates the branch only when the update changed files,
#     through the API (stubbed here), reports ready only then, and leaves HEAD
#     detached so create-pull-request fetches the base and cherry-picks onto it
#     instead of resetting to an origin/<branch> ref that was never fetched.
#   * Inputs reach both scripts through env:, never interpolated into run:.
#
# The test extracts the shipped run: blocks from action.yml and runs them
# against a scratch origin repository, so it fails if action.yml drifts.
#
# Usage: bash actions/drupal-security-update/test-hotfix-branch.sh
# Requires: bash, git, ruby (for YAML parsing), jq. No network, no credentials.

set -uo pipefail

scriptDir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
actionYml="${scriptDir}/action.yml"

failures=0
fail() { printf '  [FAIL] %s\n' "$1"; failures=$((failures + 1)); }
pass() { printf '  [ OK ] %s\n' "$1"; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (expected '$3', got '$2')"; fi; }

for tool in ruby git jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf 'test-hotfix-branch: %s is required\n' "$tool"
    exit 1
  fi
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# ---------------------------------------------------------------------------
# Extract both run: blocks. They must contain no ${{ }} expressions: every
# input reaches them through env:.
# ---------------------------------------------------------------------------
# shellcheck disable=SC2016 # Ruby source, not shell.
ruby -ryaml -e '
  y = YAML.load_file(ARGV[0])
  steps = y["runs"]["steps"]
  { "resolve-base" => ARGV[1], "hotfix-branch" => ARGV[2] }.each do |id, out|
    step = steps.find { |s| s["id"] == id }
    abort "#{id} step not found" unless step && step["run"]
    if step["run"] =~ /\$\{\{/
      abort "#{id} interpolates a ${{ }} expression into run:; pass it through env: instead"
    end
    File.write(out, step["run"])
  end
  defaults = y["inputs"]
  File.write(ARGV[3], defaults["release_tag_pattern"]["default"])
  idx = steps.index { |s| s["id"] == "resolve-base" }
  install = steps.index { |s| s["name"] == "Install dependencies" }
  abort "resolve-base must run before Install dependencies" unless idx && install && idx < install
  hf = steps.index { |s| s["id"] == "hotfix-branch" }
  cpr = steps.index { |s| s["id"] == "create-pr" }
  abort "hotfix-branch must run before create-pr" unless hf && cpr && hf < cpr
  base = steps[cpr]["with"]["base"].to_s
  abort "create-pr base is not the resolved base" unless base.include?("steps.resolve-base.outputs.base_branch")
  abort "create-pr is not gated on the hotfix branch being ready" unless steps[cpr]["if"].to_s.include?("steps.hotfix-branch.outputs.ready == \x27true\x27")
  ex = steps.find { |s| s["id"] == "existing-pr" }
  abort "existing-pr does not read the resolved base" unless ex["env"].to_s.include?("steps.resolve-base.outputs.base_branch") && !ex["with"]["script"].include?("inputs.base_branch")
' "$actionYml" "${work}/resolve.sh" "${work}/create.sh" "${work}/default-pattern" || exit 1
pass "extracted both run: blocks; inputs come from env:, steps are in order, both base: uses are wired to the resolved base"
defaultPattern="$(cat "${work}/default-pattern")"

# ---------------------------------------------------------------------------
# A scratch origin with release tags, and a clone of it on main.
# ---------------------------------------------------------------------------
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

seed="${work}/seed"
git init -q -b main "$seed"
commit() { echo "$1" >"${seed}/file.txt"; git -C "$seed" add file.txt; git -C "$seed" commit -q -m "$1"; git -C "$seed" rev-parse HEAD; }
sha93="$(commit 'release 2027.9.3')";  git -C "$seed" tag 2027.9.3
sha10="$(commit 'release 2027.10.0')"; git -C "$seed" tag -a -m 'prod' 2027.10.0
commit 'release candidate' >/dev/null; git -C "$seed" tag 2027.11.0-rc1
commit 'legacy' >/dev/null;           git -C "$seed" tag release-v2.110.0-1e2cb8980
mainSha="$(commit 'main work after the release')"
git clone -q --bare "$seed" "${work}/origin.git"

fresh_clone() {
  rm -rf "${work}/clone"
  git clone -q "${work}/origin.git" "${work}/clone"
}

# run_resolve <create_hotfix_branch> [pattern] [production_branch] : runs the resolve step in the clone.
run_resolve() {
  OUT="${work}/out"; : >"$OUT"
  (
    cd "${work}/clone" || exit 1
    GITHUB_OUTPUT="$OUT" CREATE_HOTFIX_BRANCH="$1" BASE_BRANCH=main \
      HOTFIX_BRANCH_PREFIX="hotfix/" RELEASE_TAG_PATTERN="${2:-$defaultPattern}" \
      PRODUCTION_BRANCH="${3-production}" bash "${work}/resolve.sh"
  ) >"${work}/stdout" 2>&1
}
out() { sed -n "s/^$1=//p" "$OUT" | tail -1; }

# ---------------------------------------------------------------------------
echo "1. Option off: base_branch is used and nothing is checked out"
fresh_clone
if run_resolve false; then pass "step succeeds"; else fail "step failed: $(cat "${work}/stdout")"; fi
check "base_branch" "$(out base_branch)" "main"
check "HEAD unchanged" "$(git -C "${work}/clone" rev-parse HEAD)" "$mainSha"

echo "2. Option on, no hotfix branch yet"
fresh_clone
if run_resolve true; then pass "step succeeds"; else fail "step failed: $(cat "${work}/stdout")"; fi
check "latest tag by numeric version, rc ignored" "$(out release_tag)" "2027.10.0"
check "hotfix branch name" "$(out base_branch)" "hotfix/2027.10.1"
check "annotated tag peeled to its commit" "$(out target_sha)" "$sha10"
check "needs_create" "$(out needs_create)" "true"
check "release code checked out" "$(git -C "${work}/clone" rev-parse HEAD)" "$sha10"
check "nothing created on origin" "$(git -C "${work}/origin.git" branch --list 'hotfix/*' | wc -l | tr -d ' ')" "0"

echo "3. Option on, hotfix branch already exists: it is reused at its tip"
git -C "$seed" checkout -q -b hotfix/2027.10.1 "$sha10"
hotfixTip="$(commit 'hotfix in progress')"
git -C "$seed" push -q "${work}/origin.git" hotfix/2027.10.1
git -C "$seed" checkout -q main
fresh_clone
if run_resolve true; then pass "step succeeds"; else fail "step failed: $(cat "${work}/stdout")"; fi
check "hotfix branch name" "$(out base_branch)" "hotfix/2027.10.1"
check "target is the branch tip" "$(out target_sha)" "$hotfixTip"
check "needs_create" "$(out needs_create)" "false"
check "branch tip checked out" "$(git -C "${work}/clone" rev-parse HEAD)" "$hotfixTip"

echo "4. A project-specific pattern (release-vX.Y.Z-<sha> tags)"
fresh_clone
if run_resolve true '^release-v([0-9]+)\.([0-9]+)\.([0-9]+)-'; then pass "step succeeds"; else fail "step failed: $(cat "${work}/stdout")"; fi
check "hotfix branch name" "$(out base_branch)" "hotfix/2.110.1"

echo "5. No tag matches: the step fails rather than falling back to base_branch"
fresh_clone
if run_resolve true '^nomatch-([0-9]+)\.([0-9]+)\.([0-9]+)$'; then fail "step should fail"; else pass "step fails"; fi
check "no base_branch written" "$(out base_branch)" ""

# ---------------------------------------------------------------------------
# The create step, with curl stubbed to record the API call.
# ---------------------------------------------------------------------------
stubBin="${work}/bin"; mkdir -p "$stubBin"
cat >"${stubBin}/curl" <<'STUB'
#!/usr/bin/env bash
# Record the call; answer like the GitHub API.
printf '%s\n' "$@" >"${CURL_LOG}"
outFile=""
while [ $# -gt 0 ]; do
  case "$1" in -o) outFile="$2"; shift ;; esac
  shift
done
echo '{}' >"${outFile:-/dev/null}"
printf '%s' "${CURL_CODE:-201}"
STUB
chmod +x "${stubBin}/curl"

# run_create <needs_create> [http code]
run_create() {
  OUT="${work}/out"; : >"$OUT"; : >"${work}/curl.log"
  (
    cd "${work}/clone" || exit 1
    PATH="${stubBin}:$PATH" CURL_LOG="${work}/curl.log" CURL_CODE="${2:-201}" \
      GITHUB_OUTPUT="$OUT" GITHUB_REPOSITORY=phase2/example GITHUB_API_URL=https://api.example.test \
      GH_TOKEN=test-token HOTFIX_BRANCH=hotfix/2027.10.1 TARGET_SHA="$sha10" \
      NEEDS_CREATE="$1" RELEASE_TAG=2027.10.0 \
      bash "${work}/create.sh"
  ) >"${work}/stdout" 2>&1
}

echo "6. Create step: the update changed nothing, so no branch is created"
fresh_clone; git -C "${work}/clone" checkout -q --detach "$sha10"
if run_create true; then pass "step succeeds"; else fail "step failed: $(cat "${work}/stdout")"; fi
check "created" "$(out created)" "false"
check "not ready, so create-pr is skipped" "$(out ready)" "false"
check "no API call" "$(wc -c <"${work}/curl.log" | tr -d ' ')" "0"

echo "7. Create step: changes present, branch missing, so it is created via the API"
fresh_clone; git -C "${work}/clone" checkout -q --detach "$sha10"
echo 'updated lock' >"${work}/clone/file.txt"
if run_create true; then pass "step succeeds"; else fail "step failed: $(cat "${work}/stdout")"; fi
check "created" "$(out created)" "true"
check "POSTs to the refs API" "$(grep -c '^https://api.example.test/repos/phase2/example/git/refs$' "${work}/curl.log")" "1"
check "uses github_token" "$(grep -c '^Authorization: Bearer test-token$' "${work}/curl.log")" "1"
payload="$(grep '^{' "${work}/curl.log")"
check "ref in payload" "$(jq -r .ref <<<"$payload")" "refs/heads/hotfix/2027.10.1"
check "sha in payload" "$(jq -r .sha <<<"$payload")" "$sha10"
check "ready" "$(out ready)" "true"
check "HEAD still detached at the target" "$(git -C "${work}/clone" symbolic-ref -q HEAD || git -C "${work}/clone" rev-parse HEAD)" "$sha10"
check "changes left for create-pull-request" "$(git -C "${work}/clone" status --porcelain | tr -d ' ')" "Mfile.txt"

echo "8. Create step: branch already exists, so no API call"
fresh_clone; git -C "${work}/clone" checkout -q --detach "$hotfixTip"
echo 'updated lock' >"${work}/clone/file.txt"
if run_create false; then pass "step succeeds"; else fail "step failed: $(cat "${work}/stdout")"; fi
check "created" "$(out created)" "false"
check "no API call" "$(wc -c <"${work}/curl.log" | tr -d ' ')" "0"
check "ready" "$(out ready)" "true"
check "HEAD still detached at the target" "$(git -C "${work}/clone" symbolic-ref -q HEAD || git -C "${work}/clone" rev-parse HEAD)" "$hotfixTip"

echo "9. Create step: the API refuses, so the step fails"
fresh_clone; git -C "${work}/clone" checkout -q --detach "$sha10"
echo 'updated lock' >"${work}/clone/file.txt"
if run_create true 403; then fail "step should fail on HTTP 403"; else pass "step fails on HTTP 403"; fi

# ---------------------------------------------------------------------------
# production_branch: the release tag on its tip wins over a newer tag.
# ---------------------------------------------------------------------------
echo "10. production branch exists: the tag on its tip names the hotfix"
git -C "$seed" push -q "${work}/origin.git" "${sha93}:refs/heads/production"
fresh_clone
if run_resolve true; then pass "step succeeds"; else fail "step failed: $(cat "${work}/stdout")"; fi
check "release tag is production's, not the newest tag" "$(out release_tag)" "2027.9.3"
check "hotfix branch name" "$(out base_branch)" "hotfix/2027.9.4"
check "target is production's tip" "$(out target_sha)" "$sha93"
check "release_source" "$(out release_source)" "production"
check "production's code checked out" "$(git -C "${work}/clone" rev-parse HEAD)" "$sha93"

echo "11. production_branch '': the latest tag is used even though production exists"
fresh_clone
if run_resolve true "$defaultPattern" ""; then pass "step succeeds"; else fail "step failed: $(cat "${work}/stdout")"; fi
check "latest tag" "$(out release_tag)" "2027.10.0"
check "release_source" "$(out release_source)" ""

echo "12. production's tip has no release tag: the step fails"
git -C "$seed" push -q -f "${work}/origin.git" "${mainSha}:refs/heads/production"
fresh_clone
if run_resolve true; then fail "step should fail"; else pass "step fails"; fi
check "no base_branch written" "$(out base_branch)" ""

echo
if [ "$failures" -gt 0 ]; then
  printf 'test-hotfix-branch: %d check(s) failed\n' "$failures"
  exit 1
fi
printf 'test-hotfix-branch: all checks passed\n'
