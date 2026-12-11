#!/usr/bin/env bash

set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
: "${AETHER_ACTION_PATH:=$repo_root}"
fixtures="$repo_root/tests/fixtures"
stub_bin="$repo_root/tests/bin"
parser="$repo_root/tests/parse-github-output.py"

if command -v python3 > /dev/null 2>&1; then
  python_bin=python3
else
  python_bin=python
fi

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_equal() {
  local expected="$1" actual="$2" context="$3"
  [ "$actual" = "$expected" ] || fail "$context: expected '$expected', got '$actual'"
}

actual_env=$(awk '
  /^    - name: Run aether$/ { step = 1; next }
  step && /^      env:$/ { env = 1; next }
  env && /^      run:/ { exit }
  env { sub(/^        /, ""); print }
' "$repo_root/action.yml")
expected_env='AETHER_ACTION_PATH: ${{ github.action_path }}
COMMAND: ${{ inputs.command }}
WORKING_DIR: ${{ inputs.working-directory }}
APP_NAME: ${{ inputs.app-name }}
UPDATE_PATH: ${{ inputs.update-contents-path }}
TARGET_BIN: ${{ inputs.target-binary-version }}
PLATFORM: ${{ inputs.platform }}
DEPLOYMENT_NAME: ${{ inputs.deployment-name }}
DESCRIPTION: ${{ inputs.description }}
MANDATORY: ${{ inputs.mandatory }}
ROLLOUT: ${{ inputs.rollout }}
DISABLED: ${{ inputs.disabled }}
NO_DUP: ${{ inputs.no-duplicate-release-error }}
FORCE: ${{ inputs.force }}
CI_METADATA: ${{ inputs.ci-metadata }}
BUNDLE_NAME: ${{ inputs.bundle-name }}
ENTRY_FILE: ${{ inputs.entry-file }}
GRADLE_FILE: ${{ inputs.gradle-file }}
PLIST_FILE: ${{ inputs.plist-file }}
OUTPUT_DIR: ${{ inputs.output-dir }}
SOURCEMAP_OUTPUT: ${{ inputs.sourcemap-output }}
PRIVATE_KEY_PATH: ${{ inputs.private-key-path }}
PRIVATE_KEY_PATHS: ${{ inputs.private-key-paths }}
USE_HERMES: ${{ inputs.use-hermes }}
DEVELOPMENT: ${{ inputs.development }}'
assert_equal "$expected_env" "$actual_env" "Run aether environment"

declared_inputs=$(awk '
  /^inputs:$/ { section = 1; next }
  /^[a-z]/ { section = 0 }
  section && /^  [a-z][a-z0-9-]*:$/ { sub(/^  /, ""); sub(/:$/, ""); print }
' "$repo_root/action.yml" | sort -u)
referenced_inputs=$(grep -o 'inputs\.[a-z][a-z0-9-]*' "$repo_root/action.yml" | sed 's/^inputs\.//' | sort -u)
[ -n "$referenced_inputs" ] || fail "no inputs referenced in action.yml"
undeclared_inputs=$(comm -13 <(printf '%s\n' "$declared_inputs") <(printf '%s\n' "$referenced_inputs"))
assert_equal "" "$undeclared_inputs" "inputs referenced in action.yml but not declared"

actual_run=$(awk '
  /^    - name: Run aether$/ { step = 1; next }
  step && /^      run:/ { sub(/^      run: /, ""); print; exit }
' "$repo_root/action.yml")
assert_equal 'bash "$AETHER_ACTION_PATH/scripts/run-aether.sh"' "$actual_run" "Run aether invocation"

install_pin=$(awk 'match($0, /@aetherpush\/cli@[0-9]+\.[0-9]+\.[0-9]+/) { print substr($0, RSTART + 16, RLENGTH - 16); exit }' "$repo_root/action.yml")
expected_pin=$(awk -F'"' '/EXPECTED="[0-9]+\.[0-9]+\.[0-9]+"/ { print $2; exit }' "$repo_root/action.yml")
fixture_pin=$(tr -d ' \r\n' < "$fixtures/CLI_VERSION")
assert_equal "$install_pin" "$expected_pin" "CLI pins"
assert_equal "$install_pin" "$fixture_pin" "fixture provenance"

test_tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/aether-action-tests.XXXXXX")
case "$test_tmp_root" in
  */aether-action-tests.*) ;;
  *) fail "unexpected temporary directory '$test_tmp_root'" ;;
esac
trap 'rm -r "$test_tmp_root"' EXIT

run_case() {
  local name="$1" fixture="$2" expected_exit="$3" expected_outputs="$4" expected_diagnostic="$5"
  shift 5
  local case_dir="$test_tmp_root/$name"
  local working_dir="$case_dir/work"
  mkdir -p "$working_dir"
  local logical_working_dir
  logical_working_dir=$(cd "$working_dir" && pwd -L)
  local output_file="$case_dir/github-output"
  local trace_file="$case_dir/trace"
  local log_file="$case_dir/log"
  local runner_temp="$case_dir/runner-temp"
  mkdir -p "$runner_temp"
  local decoy='{"label":"decoy","blobUrl":"https://example.invalid/decoy","manifestBlobUrl":"https://example.invalid/decoy-manifest"}'
  printf '%s\n' "$decoy" > "$working_dir/release.json"
  : > "$output_file"

  set +e
  (
    export PATH="$stub_bin:$PATH"
    export AETHER_STUB_FIXTURE="$fixtures/$fixture"
    export AETHER_STUB_TRACE="$trace_file"
    export AETHER_STUB_VERSION_FILE="$fixtures/CLI_VERSION"
    export GITHUB_OUTPUT="$output_file"
    export RUNNER_TEMP="$runner_temp"
    export COMMAND="${COMMAND:-release-react}"
    export WORKING_DIR="$working_dir"
    export APP_NAME="${APP_NAME:-FixtureApp}"
    export UPDATE_PATH="${UPDATE_PATH:-}"
    export TARGET_BIN="${TARGET_BIN:-}"
    export PLATFORM="${PLATFORM:-ios}"
    export DEPLOYMENT_NAME="${DEPLOYMENT_NAME:-Staging}"
    export DESCRIPTION="${DESCRIPTION:-}"
    export MANDATORY="${MANDATORY:-false}"
    export ROLLOUT="${ROLLOUT:-100}"
    export DISABLED="${DISABLED:-false}"
    export NO_DUP="${NO_DUP:-false}"
    export FORCE="${FORCE:-false}"
    export CI_METADATA="${CI_METADATA:-true}"
    export BUNDLE_NAME="${BUNDLE_NAME:-}"
    export ENTRY_FILE="${ENTRY_FILE:-}"
    export GRADLE_FILE="${GRADLE_FILE:-}"
    export PLIST_FILE="${PLIST_FILE:-}"
    export OUTPUT_DIR="${OUTPUT_DIR:-}"
    export SOURCEMAP_OUTPUT="${SOURCEMAP_OUTPUT:-}"
    export PRIVATE_KEY_PATH="${PRIVATE_KEY_PATH:-}"
    export PRIVATE_KEY_PATHS="${PRIVATE_KEY_PATHS:-}"
    export USE_HERMES="${USE_HERMES:-}"
    export DEVELOPMENT="${DEVELOPMENT:-false}"
    if [ -n "${AETHER_SCRIPT_BODY:-}" ]; then
      bash -c "$AETHER_SCRIPT_BODY"
    else
      bash "$AETHER_ACTION_PATH/scripts/run-aether.sh"
    fi
  ) > "$log_file" 2>&1
  local exit_code=$?
  set -e

  if [ "$exit_code" != "$expected_exit" ]; then
    cat "$log_file" >&2
    fail "$name exit: expected '$expected_exit', got '$exit_code'"
  fi
  "$python_bin" "$parser" "$output_file" "$expected_outputs"
  grep -Fq -- "$expected_diagnostic" "$log_file" || fail "$name diagnostic"
  if [ "${EXPECT_CLI_SKIPPED:-false}" = "true" ]; then
    [ ! -e "$trace_file" ] || fail "$name ran the CLI"
  fi

  assert_equal "$decoy" "$(cat "$working_dir/release.json")" "$name workspace decoy"
  [ ! -e "$working_dir/release.json.tmp" ] || fail "$name workspace release.json.tmp"
  [ ! -e "$runner_temp/aether-release.json.tmp" ] || fail "$name leftover aether-release.json.tmp"

  if [ "$expected_exit" = "0" ] && [ "$expected_outputs" != "skip" ]; then
    [ -f "$runner_temp/aether-release.json" ] || fail "$name aether-release.json missing"
    assert_equal "1" "$(wc -l < "$runner_temp/aether-release.json" | tr -d ' ')" "$name aether-release.json lines"
    jq -e 'has("label") and (has("blobUrl") | not) and (has("manifestBlobUrl") | not)' "$runner_temp/aether-release.json" > /dev/null
    local mapped_label
    mapped_label=$(jq -r '.label' "$runner_temp/aether-release.json")
    [ "$mapped_label" != "decoy" ] || fail "$name mapped decoy label"
    assert_equal "cwd=$logical_working_dir" "$(awk 'NR == 1 { print; exit }' "$trace_file")" "$name cwd"
    local expected_trace="$1"
    assert_equal "$expected_trace" "$(awk 'NR > 1 { print }' "$trace_file")" "$name argv"
  fi
}

PRIVATE_KEY_PATH="$test_tmp_root/signing.pem" run_case \
  signed signed.stdout 0 signed 'Running: aether release-react' \
  'arg=release-react
arg=FixtureApp
arg=ios
arg=-d
arg=Staging
arg=-r
arg=100
arg=-k
arg='"$test_tmp_root"'/signing.pem
arg=--json'

USE_HERMES=true PLATFORM=android run_case \
  hermes-forced unsigned.stdout 0 unsigned 'Running: aether release-react' \
  'arg=release-react
arg=FixtureApp
arg=android
arg=-d
arg=Staging
arg=-r
arg=100
arg=--useHermes
arg=--json'

USE_HERMES=false PLATFORM=android run_case \
  hermes-opt-out unsigned.stdout 0 unsigned 'Running: aether release-react' \
  'arg=release-react
arg=FixtureApp
arg=android
arg=-d
arg=Staging
arg=-r
arg=100
arg=--useHermes=false
arg=--json'

USE_HERMES=False PLATFORM=android run_case \
  hermes-opt-out-capitalized unsigned.stdout 0 unsigned 'Running: aether release-react' \
  'arg=release-react
arg=FixtureApp
arg=android
arg=-d
arg=Staging
arg=-r
arg=100
arg=--useHermes=false
arg=--json'

USE_HERMES=yes PLATFORM=android run_case \
  hermes-unrecognized unsigned.stdout 1 failure "::error::Input 'use-hermes' must be 'true', 'false' or empty."

keys="$test_tmp_root/keys"
mkdir -p "$keys/directory.pem"
printf 'rsa fixture\n' > "$keys/rsa.pem"
printf 'ml-dsa fixture\n' > "$keys/ml dsa.pem"
printf 'rsa fixture\n' > "$keys/rsa-copy.pem"
printf 'rsa\r\n fixture' > "$keys/rsa-reflowed.pem"
printf 'Bag Attributes friendlyName: caf\351\nfirst key\n' > "$keys/latin1-first.pem"
printf 'Bag Attributes friendlyName: caf\351\nsecond key\n' > "$keys/latin1-second.pem"
printf 'backslash fixture\n' > "$keys/back.pem"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) back_key="$keys/back.pem" ;;
  *)
    back_key="$keys\\back.pem"
    printf 'backslash fixture\n' > "$back_key"
    ;;
esac
: > "$keys/empty.pem"
printf '\r\n' > "$keys/blank.pem"

PRIVATE_KEY_PATHS='../../keys/rsa.pem
'"$keys"'/ml dsa.pem
' run_case \
  two-keys signed.stdout 0 signed "::notice::Signing with 2 keys from 'private-key-paths'." \
  'arg=release-react
arg=FixtureApp
arg=ios
arg=-d
arg=Staging
arg=-r
arg=100
arg=-k
arg=../../keys/rsa.pem
arg=-k
arg='"$keys"'/ml dsa.pem
arg=--json'

PRIVATE_KEY_PATHS="  $keys/ml dsa.pem"$'\r\n'"$back_key "$'\r\n\t'"$keys/rsa.pem" run_case \
  keys-crlf-backslash-order signed.stdout 0 signed "::notice::Signing with 3 keys from 'private-key-paths'." \
  'arg=release-react
arg=FixtureApp
arg=ios
arg=-d
arg=Staging
arg=-r
arg=100
arg=-k
arg='"$keys"'/ml dsa.pem
arg=-k
arg='"$back_key"'
arg=-k
arg='"$keys"'/rsa.pem
arg=--json'

PRIVATE_KEY_PATH="$keys/rsa.pem" PRIVATE_KEY_PATHS="$keys/ml dsa.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-both-inputs signed.stdout 1 failure "::error::Set either 'private-key-path' or 'private-key-paths', not both."

PRIVATE_KEY_PATHS="$keys/rsa.pem"$'\n\n'"$keys/ml dsa.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-interior-blank signed.stdout 1 failure "::error::Line 2 of 'private-key-paths' is empty."

PRIVATE_KEY_PATHS=$'\n'"$keys/rsa.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-leading-blank signed.stdout 1 failure "::error::Line 1 of 'private-key-paths' is empty."

PRIVATE_KEY_PATHS="$keys/rsa.pem"$'\n\n' EXPECT_CLI_SKIPPED=true run_case \
  keys-trailing-empty-expression signed.stdout 1 failure "::error::Line 2 of 'private-key-paths' is empty."

PRIVATE_KEY_PATHS=$'\n\n' EXPECT_CLI_SKIPPED=true run_case \
  keys-only-blank-lines signed.stdout 1 failure "::error::Line 1 of 'private-key-paths' is empty."

PRIVATE_KEY_PATHS='   ' EXPECT_CLI_SKIPPED=true run_case \
  keys-whitespace-only signed.stdout 1 failure "::error::Line 1 of 'private-key-paths' is empty."

PRIVATE_KEY_PATHS="$keys/rsa.pem"$'\n'"$keys/missing.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-missing-file signed.stdout 1 failure "::error::Signing key file '$keys/missing.pem' (line 2 of 'private-key-paths') does not exist or is not a regular file."

PRIVATE_KEY_PATHS="$keys/directory.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-directory signed.stdout 1 failure "::error::Signing key file '$keys/directory.pem' (line 1 of 'private-key-paths') does not exist or is not a regular file."

PRIVATE_KEY_PATHS="$keys/rsa.pem"$'\n'"$keys/empty.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-empty-file signed.stdout 1 failure "::error::Signing key file '$keys/empty.pem' (line 2 of 'private-key-paths') is empty."

PRIVATE_KEY_PATHS="$keys/rsa.pem"$'\n'"$keys/blank.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-blank-file signed.stdout 1 failure "::error::Signing key file '$keys/blank.pem' (line 2 of 'private-key-paths') is empty."

PRIVATE_KEY_PATHS="$keys/rsa.pem"$'\n'"$keys/ml dsa.pem"$'\n'"$keys/rsa-copy.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-same-contents signed.stdout 1 failure "::error::Lines 1 and 3 of 'private-key-paths' hold the same signing key."

PRIVATE_KEY_PATHS="$keys/rsa.pem"$'\n'"$keys/rsa.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-same-path signed.stdout 1 failure "::error::Lines 1 and 2 of 'private-key-paths' hold the same signing key."

PRIVATE_KEY_PATHS="$keys/rsa-reflowed.pem"$'\n'"$keys/rsa.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-same-text-other-whitespace signed.stdout 1 failure "::error::Lines 1 and 2 of 'private-key-paths' hold the same signing key."

LC_ALL=en_US.UTF-8 PRIVATE_KEY_PATHS="$keys/latin1-first.pem"$'\n'"$keys/latin1-second.pem" run_case \
  keys-distinct-after-non-utf8-byte signed.stdout 0 signed "::notice::Signing with 2 keys from 'private-key-paths'." \
  'arg=release-react
arg=FixtureApp
arg=ios
arg=-d
arg=Staging
arg=-r
arg=100
arg=-k
arg='"$keys"'/latin1-first.pem
arg=-k
arg='"$keys"'/latin1-second.pem
arg=--json'

PRIVATE_KEY_PATHS="$keys/rsa.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-single-path signed.stdout 1 failure "::error::Input 'private-key-paths' needs at least two paths, one per line, and found 1. For a single key use 'private-key-path'."

PRIVATE_KEY_PATHS="$keys/rsa.pem"$'\n' EXPECT_CLI_SKIPPED=true run_case \
  keys-last-line-dropped signed.stdout 1 failure "::error::Input 'private-key-paths' needs at least two paths, one per line, and found 1."

COMMAND=release UPDATE_PATH=./bundle.js TARGET_BIN=2.0.0 PRIVATE_KEY_PATHS="$keys/rsa.pem" EXPECT_CLI_SKIPPED=true run_case \
  keys-release-command unsigned.stdout 1 failure "::error::Input 'private-key-paths' applies to 'release-react' only."

COMMAND=release UPDATE_PATH=./bundle.js TARGET_BIN=2.0.0 PRIVATE_KEY_PATH="$keys/rsa.pem" run_case \
  key-release-command-ignored unsigned.stdout 0 unsigned "::warning::Input 'private-key-path' applies to 'release-react' only. The action does not pass it to the CLI for 'release'." \
  'arg=release
arg=FixtureApp
arg=./bundle.js
arg=2.0.0
arg=-d
arg=Staging
arg=-r
arg=100
arg=--json'

COMMAND=release UPDATE_PATH=./bundle.js TARGET_BIN=2.0.0 DEPLOYMENT_NAME=Production ROLLOUT=25 DESCRIPTION='fixture release' CI_METADATA=false run_case \
  unsigned unsigned.stdout 0 unsigned 'Running: aether release' \
  'arg=release
arg=FixtureApp
arg=./bundle.js
arg=2.0.0
arg=-d
arg=Production
arg=-r
arg=25
arg=--description
arg=fixture release
arg=--no-ci-metadata
arg=--json'

run_case empty empty.stdout 1 failure 'This indicates a CLI bug'
NO_DUP=true run_case empty-duplicate empty.stdout 0 skip "::warning::CLI exited 0 without printing a release object. With 'no-duplicate-release-error' on"
run_case invalid invalid.stdout 1 failure 'This indicates a CLI bug'
NO_DUP=true run_case wrong-shape wrong-shape.stdout 1 failure 'This indicates a CLI bug'

unset_dir="$test_tmp_root/unset-runner-temp"
mkdir -p "$unset_dir/work"
: > "$unset_dir/github-output"
set +e
(
  export PATH="$stub_bin:$PATH"
  export AETHER_STUB_FIXTURE="$fixtures/unsigned.stdout"
  export AETHER_STUB_TRACE="$unset_dir/trace"
  export AETHER_STUB_VERSION_FILE="$fixtures/CLI_VERSION"
  export GITHUB_OUTPUT="$unset_dir/github-output"
  export COMMAND=release-react
  export WORKING_DIR="$unset_dir/work"
  export APP_NAME=FixtureApp
  export UPDATE_PATH=
  export TARGET_BIN=
  export PLATFORM=ios
  export DEPLOYMENT_NAME=Staging
  export DESCRIPTION=
  export MANDATORY=false
  export ROLLOUT=100
  export DISABLED=false
  export NO_DUP=false
  export FORCE=false
  export CI_METADATA=true
  export BUNDLE_NAME=
  export ENTRY_FILE=
  export GRADLE_FILE=
  export PLIST_FILE=
  export OUTPUT_DIR=
  export SOURCEMAP_OUTPUT=
  export PRIVATE_KEY_PATH=
  export PRIVATE_KEY_PATHS=
  export USE_HERMES=false
  export DEVELOPMENT=false
  env -u RUNNER_TEMP bash "$AETHER_ACTION_PATH/scripts/run-aether.sh"
) > "$unset_dir/log" 2>&1
unset_exit=$?
set -e
[ "$unset_exit" = "1" ] || fail "unset RUNNER_TEMP exit: expected '1', got '$unset_exit'"
grep -Fq '::error::RUNNER_TEMP is unset or not a directory' "$unset_dir/log" || fail "unset RUNNER_TEMP diagnostic"
[ ! -e "$unset_dir/work/release.json" ] || fail "unset RUNNER_TEMP wrote workspace release.json"

printf 'PASS: 31 step script executions (30 fixture cases, 1 unset RUNNER_TEMP)\n'
