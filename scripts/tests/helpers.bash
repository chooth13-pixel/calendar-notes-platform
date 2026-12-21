# Shared setup for the script tests: the bats helpers, the mock tools, and a throwaway repo.

# Reason: "run --separate-stderr" needs bats 1.5.0 or newer.
bats_require_minimum_version 1.5.0

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

# use_fakes: puts the mock tools in scripts/tests/fakes first on this test's PATH, so the scripts call them instead of the real kubectl, helm, helmfile, trivy and git-cliff. Each call is written to a log file. The change ends with the test. yq is not mocked: the off check's tests read real filled-in charts with it, so YQ, when set, still names it.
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

# make_platform_repo: makes a throwaway platform repo with a copy of the pipeline, the scan review, the exceptions generator and the chart image list, with their shared scripts/lib/, mock scripts/script-tests.sh, scripts/shell-checks.sh and scripts/secret-scan.sh, and a small helmfile.d/20-observability.yaml.gotmpl, on main with one commit. The mock tools never read the helmfile, so it only has to exist. The mock script-tests.sh records its call and passes, so a test run never starts the script tests inside itself. Its scripts/commit-message.sh is a mock too, which records its call and passes, so the tests' own commit messages need no type. A CHANGELOG.md with only its title gives the changelog step a file to add to, a copy of .gitignore says which review files git ignores, and an empty decisions file with the exception files written from it lets the exceptions check pass.
# Use it as: make_platform_repo "<folder>"
make_platform_repo() {
  local dir=$1 source="$BATS_TEST_DIRNAME/../.."
  git init --quiet --initial-branch=main "$dir"
  mkdir "$dir/scripts" "$dir/observability" "$dir/helmfile.d"
  cp "$source/scripts/pipeline.sh" "$source/scripts/scan-review.sh" "$source/scripts/exceptions.sh" "$source/scripts/chart-images.sh" "$dir/scripts/"
  cp -R "$source/scripts/lib" "$dir/scripts/"
  printf '#!/usr/bin/env bash\necho "script-tests.sh" >> "$FAKE_LOG"\n' > "$dir/scripts/script-tests.sh"
  chmod +x "$dir/scripts/script-tests.sh"
  printf '#!/usr/bin/env bash\necho "shell-checks.sh" >> "$FAKE_LOG"\n' > "$dir/scripts/shell-checks.sh"
  printf '#!/usr/bin/env bash\necho "secret-scan.sh" >> "$FAKE_LOG"\n' > "$dir/scripts/secret-scan.sh"
  chmod +x "$dir/scripts/secret-scan.sh"
  chmod +x "$dir/scripts/shell-checks.sh"
  printf '#!/usr/bin/env bash\necho "commit-message.sh $*" >> "$FAKE_LOG"\n' > "$dir/scripts/commit-message.sh"
  chmod +x "$dir/scripts/commit-message.sh"
  printf '# Changelog\n' > "$dir/CHANGELOG.md"
  cp "$source/.gitignore" "$dir/"
  printf 'releases: []\n' > "$dir/helmfile.d/20-observability.yaml.gotmpl"
  mkdir "$dir/security"
  printf 'images: []\n' > "$dir/security/exceptions.yaml"
  "$dir/scripts/exceptions.sh" > /dev/null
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

# stub_charts: sets the filled-in charts that the mock helmfile prints, as YAML documents, each starting with Helm's "# Source:" line.
# Use it as: stub_charts "<documents>"
stub_charts() {
  local charts=$1
  export FAKE_CHARTS="$charts"
}

# stub_scan_findings: sets the Trivy report the mock trivy writes for each image the scan review scans: the chart's image, quay.io/example/tool:1.0, with the given findings in its program, bin/tool.
# Use it as: stub_scan_findings "<finding objects, comma-separated>", each made with finding_json
stub_scan_findings() {
  local findings=$1
  export FAKE_SCAN_REPORT="{\"ArtifactName\": \"quay.io/example/tool:1.0\", \"Results\": [{\"Target\": \"bin/tool\", \"Class\": \"lang-pkgs\", \"Vulnerabilities\": [$findings]}]}"
}

# finding_json: prints one Trivy finding in a Go program's library, rated HIGH, with the package's full ID, a title ("Title of <finding>" unless given) and a description (empty unless given).
# Use it as: finding_json "<finding>" "<package>" "<version>" "<fixed version>" [ "<title>" "<description>" ]
finding_json() {
  local finding=$1 package=$2 version=$3 fixed=$4 title=${5-Title of $1} description=${6-}
  printf '{"VulnerabilityID": "%s", "Title": "%s", "Description": "%s", "Severity": "HIGH", "PkgName": "%s", "InstalledVersion": "%s", "PkgIdentifier": {"PURL": "pkg:golang/%s@%s"}, "FixedVersion": "%s"}' "$finding" "$title" "$description" "$package" "$version" "$package" "$version" "$fixed"
}

# set_decisions: writes the throwaway repo's decisions file, security/exceptions.yaml, as a review left it.
# Use it as: set_decisions "<YAML>"
set_decisions() {
  local decisions=$1
  mkdir -p "$PLATFORM/security"
  printf '%s\n' "$decisions" > "$PLATFORM/security/exceptions.yaml"
}

# decided_entries: prints a decisions file with decided entries for the chart's image: each finding accepted for one package, with a reason.
# Use it as: decided_entries "<finding>" "<package ID>" "<reason>" [ "<finding>" "<package@version>" "<reason>" ... ]
decided_entries() {
  printf 'images:\n  - image: quay.io/example/tool\n    version: "1.0"\n    findings:\n'
  while [ $# -ge 3 ]; do
    printf '      - finding: %s\n        severity: HIGH\n        packages:\n          - %s\n        files:\n          - bin/tool\n        fixed_in: []\n        impact: Crash\n        risk: Local only\n        action: accept\n        reason: %s\n        justification: ""\n        until: "2027-01-17"\n        reviewed: "2026-12-18"\n' "$1" "$2" "$3"
    shift 3
  done
}

# decision: prints one field of one finding's entry in the throwaway repo's decisions file.
# Use it as: decision "<finding>" "<field>"
decision() {
  local finding=$1 field=$2
  FINDING="$finding" yq "
    .images[].findings[]
    | select(.finding == strenv(FINDING))
    | .$field
  " "$PLATFORM/security/exceptions.yaml"
}

# remove_decisions: removes the throwaway repo's decisions file, as before the first review.
remove_decisions() {
  rm "$PLATFORM/security/exceptions.yaml"
}

# decisions_with: prints a decisions file with one entry per image given, each decided with an action, for one package and, for a program's own library, its file. Each entry's reason is "Reason for <finding>.", a not-affected one's justification is vulnerable_code_not_in_execute_path, and an accepted one ends on 2027-01-17.
# Use it as: decisions_with "<image>" "<finding>" "<action>" "<package ID>" "<file, or empty>" [ ... five more ... ]
decisions_with() {
  printf 'images:\n'
  while [ $# -ge 5 ]; do
    printf '  - image: %s\n    version: "1.0"\n    findings:\n      - finding: %s\n        severity: HIGH\n        packages:\n          - %s\n        files: [%s]\n        fixed_in: []\n        impact: Crash\n        risk: Local only\n        action: %s\n        reason: Reason for %s.\n        justification: vulnerable_code_not_in_execute_path\n        until: "2027-01-17"\n        reviewed: "2026-12-18"\n' "$1" "$2" "$4" "$5" "$3" "$2"
    shift 5
  done
}

# change_allow_list: on the current test branch, adds an entry to the allow list by hand and commits it, so it no longer matches the decisions file.
change_allow_list() {
  printf '  - id: CVE-2026-9\n    statement: Added by hand.\n' >> "$PLATFORM/.trivyignore.yaml"
  git -C "$PLATFORM" commit --quiet --all --message "Change the allow list by hand"
}
