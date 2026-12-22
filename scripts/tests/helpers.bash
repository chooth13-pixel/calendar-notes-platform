# Reason: "run --separate-stderr" needs bats 1.5.0 or newer.
bats_require_minimum_version 1.5.0

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

use_fakes() {
  # Reason: a pipeline that runs these tests passes on its own settings, which name the real tools, so they are cleared here.
  unset CLIFF HELM HELMFILE KUBECTL TRIVY
  export PATH="$BATS_TEST_DIRNAME/fakes:$PATH"
  export FAKE_LOG="$BATS_TEST_TMPDIR/calls.log"
  : > "$FAKE_LOG"
}

isolate_git() {
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
  export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
}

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

set_up_repo() {
  isolate_git
  export PLATFORM="$BATS_TEST_TMPDIR/platform"
  export PIPELINE_KUBECONFIG="$BATS_TEST_TMPDIR/admin-login" TMPDIR="$BATS_TEST_TMPDIR/tmp"
  touch "$PIPELINE_KUBECONFIG" && mkdir "$TMPDIR"
  make_platform_repo "$PLATFORM"
}

set_test_branch() {
  local name=$1
  git -C "$PLATFORM" switch --quiet -c "test/$name" main
  echo "# $name" >> "$PLATFORM/helmfile.d/20-observability.yaml.gotmpl"
  git -C "$PLATFORM" commit --quiet --all --message "Change $name"
}

stub_scan_result() {
  local code=$1
  export FAKE_SCAN_RESULT="$code"
}

stub_install_result() {
  local code=$1
  export FAKE_INSTALL_RESULT="$code"
}

stub_off_charts() {
  local charts=$1
  export FAKE_OFF_CHARTS="$charts"
}

stub_off_result() {
  local code=$1
  export FAKE_OFF_RESULT="$code"
}

stub_charts() {
  local charts=$1
  export FAKE_CHARTS="$charts"
}

stub_scan_findings() {
  local findings=$1
  export FAKE_SCAN_REPORT="{\"ArtifactName\": \"quay.io/example/tool:1.0\", \"Results\": [{\"Target\": \"bin/tool\", \"Class\": \"lang-pkgs\", \"Vulnerabilities\": [$findings]}]}"
}

finding_json() {
  local finding=$1 package=$2 version=$3 fixed=$4 title=${5-Title of $1} description=${6-}
  printf '{"VulnerabilityID": "%s", "Title": "%s", "Description": "%s", "Severity": "HIGH", "PkgName": "%s", "InstalledVersion": "%s", "PkgIdentifier": {"PURL": "pkg:golang/%s@%s"}, "FixedVersion": "%s"}' "$finding" "$title" "$description" "$package" "$version" "$package" "$version" "$fixed"
}

set_decisions() {
  local decisions=$1
  mkdir -p "$PLATFORM/security"
  printf '%s\n' "$decisions" > "$PLATFORM/security/exceptions.yaml"
}

decided_entries() {
  printf 'images:\n  - image: quay.io/example/tool\n    version: "1.0"\n    findings:\n'
  while [ $# -ge 3 ]; do
    printf '      - finding: %s\n        severity: HIGH\n        packages:\n          - %s\n        files:\n          - bin/tool\n        fixed_in: []\n        impact: Crash\n        risk: Local only\n        action: accept\n        reason: %s\n        justification: ""\n        until: "2027-01-17"\n        reviewed: "2026-12-18"\n' "$1" "$2" "$3"
    shift 3
  done
}

decision_field() {
  local finding=$1 field=$2
  FINDING="$finding" yq "
    .images[].findings[]
    | select(.finding == strenv(FINDING))
    | .$field
  " "$PLATFORM/security/exceptions.yaml"
}

remove_decisions() {
  rm "$PLATFORM/security/exceptions.yaml"
}

decisions_with() {
  printf 'images:\n'
  while [ $# -ge 5 ]; do
    printf '  - image: %s\n    version: "1.0"\n    findings:\n      - finding: %s\n        severity: HIGH\n        packages:\n          - %s\n        files: [%s]\n        fixed_in: []\n        impact: Crash\n        risk: Local only\n        action: %s\n        reason: Reason for %s.\n        justification: vulnerable_code_not_in_execute_path\n        until: "2027-01-17"\n        reviewed: "2026-12-18"\n' "$1" "$2" "$4" "$5" "$3" "$2"
    shift 5
  done
}

change_allow_list() {
  printf '  - id: CVE-2026-9\n    statement: Added by hand.\n' >> "$PLATFORM/.trivyignore.yaml"
  git -C "$PLATFORM" commit --quiet --all --message "Change the allow list by hand"
}
