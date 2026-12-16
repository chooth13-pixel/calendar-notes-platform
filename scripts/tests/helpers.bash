# Shared setup for the script tests: the bats helpers, the mock tools, and a throwaway repo.

# Reason: "run --separate-stderr" needs bats 1.5.0 or newer.
bats_require_minimum_version 1.5.0

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

# use_fakes: puts the mock tools in scripts/tests/fakes first on this test's PATH, so the pipeline calls them instead of the real kubectl, helmfile and trivy. Each call is written to a log file. The change ends with the test. yq is not mocked: the off check's tests read real filled-in charts with it, so YQ, when set, still names it.
use_fakes() {
  # Reason: a pipeline that runs these tests passes on its own settings, which name the real tools, so they are cleared here.
  unset CLIFF HELM HELMFILE KUBECTL TRIVY
  export PATH="$BATS_TEST_DIRNAME/fakes:$PATH"
  export FAKE_LOG="$BATS_TEST_TMPDIR/calls.log"
  : > "$FAKE_LOG"
}

# isolate_git: git ignores this machine's own git settings, such as hooks, and commits under a test name.
isolate_git() {
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
  export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
}

# make_platform_repo: makes a throwaway platform repo with a copy of the pipeline, a mock scripts/script-tests.sh and a small helmfile.d/20-observability.yaml.gotmpl, on main with one commit. The mock tools never read the helmfile, so it only has to exist. The mock script-tests.sh records its call and passes, so a test run never starts the script tests inside itself. Its scripts/commit-message.sh is a mock too, which records its call and passes, so the tests' own commit messages need no type. A CHANGELOG.md with only its title gives the changelog step a file to add to.
# Use it as: make_platform_repo "<folder>"
make_platform_repo() {
  local dir=$1 source="$BATS_TEST_DIRNAME/../.."
  git init --quiet --initial-branch=main "$dir"
  mkdir "$dir/scripts" "$dir/observability" "$dir/helmfile.d"
  cp "$source/scripts/pipeline.sh" "$dir/scripts/"
  printf '#!/usr/bin/env bash\necho "script-tests.sh" >> "$FAKE_LOG"\n' > "$dir/scripts/script-tests.sh"
  chmod +x "$dir/scripts/script-tests.sh"
  printf '#!/usr/bin/env bash\necho "commit-message.sh $*" >> "$FAKE_LOG"\n' > "$dir/scripts/commit-message.sh"
  chmod +x "$dir/scripts/commit-message.sh"
  printf '# Changelog\n' > "$dir/CHANGELOG.md"
  printf 'releases: []\n' > "$dir/helmfile.d/20-observability.yaml.gotmpl"
  git -C "$dir" add --all && git -C "$dir" commit --quiet --message "Start"
}

# set_up_repo: makes the throwaway platform repo, gives the pipeline its admin login setting, and keeps its temporary files, such as the run lock, inside this test.
set_up_repo() {
  isolate_git
  export PLATFORM="$BATS_TEST_TMPDIR/platform"
  export PIPELINE_KUBECONFIG="$BATS_TEST_TMPDIR/admin-login" TMPDIR="$BATS_TEST_TMPDIR/tmp"
  touch "$PIPELINE_KUBECONFIG" && mkdir "$TMPDIR"
  make_platform_repo "$PLATFORM"
}

## Values a test depends on, set in its Arrange section

# set_test_branch: makes a test branch from main in the throwaway platform repo, and commits a change to a chart's version on it.
# Use it as: set_test_branch "<name>"
set_test_branch() {
  local name=$1
  git -C "$PLATFORM" switch --quiet -c "test/$name" main
  echo "# $name" >> "$PLATFORM/helmfile.d/20-observability.yaml.gotmpl"
  git -C "$PLATFORM" commit --quiet --all --message "Change $name"
}

# stub_scan_result: sets the exit code of the mock image scan: 0 when no finding is left, 1 when one is.
# Use it as: stub_scan_result <code>
stub_scan_result() {
  local code=$1
  export FAKE_SCAN_RESULT="$code"
}

# stub_install_result: sets the exit code of the mock chart install: 0 when every chart installs, 1 when one fails and is rolled back.
# Use it as: stub_install_result <code>
stub_install_result() {
  local code=$1
  export FAKE_INSTALL_RESULT="$code"
}

# stub_off_charts: sets the filled-in charts that the mock helmfile prints for the off settings, as YAML documents.
# Use it as: stub_off_charts "<documents>"
stub_off_charts() {
  local charts=$1
  export FAKE_OFF_CHARTS="$charts"
}

# stub_off_result: sets the exit code of the mock helmfile when it fills in the off settings: 0 when they fill in, 1 when an off file is broken.
# Use it as: stub_off_result <code>
stub_off_result() {
  local code=$1
  export FAKE_OFF_RESULT="$code"
}
