#!/usr/bin/env bats
# Behavioral tests for pipeline.sh: each test runs the whole script in a throwaway platform repo, with mock tools for kubectl, helm, helmfile, trivy and git-cliff, and the real yq. They check a run on a test branch:
# - the shell checks and secret scan it runs
# - what it installs and how main moves
# - the Gateway API definitions applied before the charts
# - a chart that fails to install
# - the off settings check
# - a finding that stops the run
# - a run on another branch
# The layout follows TESTS.md.

load helpers

setup() {
  use_fakes
  set_up_repo
}

# Feature: Pipeline checks

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# THEN the shell checks run, with ShellCheck and shfmt
# AND the secret scan runs, with gitleaks
@test "given a test branch with a chart change, when the pipeline runs, then the shell checks run, with ShellCheck and shfmt, and the secret scan runs, with gitleaks" {
  # Arrange
  set_test_branch grafana-14.7.0
  stub_scan_result 0
  stub_install_result 0

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  run grep --fixed-strings --line-regexp "shell-checks.sh" "$FAKE_LOG"
  assert_success
  run grep --fixed-strings --line-regexp "secret-scan.sh" "$FAKE_LOG"
  assert_success
}
# Feature: Install

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# THEN the charts are installed in the real cluster with the admin login
@test "given a test branch with a chart change, when the pipeline runs, then the charts are installed in the real cluster with the admin login" {
  # Arrange
  set_test_branch grafana-14.7.0
  stub_scan_result 0
  stub_install_result 0

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  run grep --fixed-strings --line-regexp "helmfile --helm-binary helm --kube-context kind-calendar-notes sync (KUBECONFIG=$PIPELINE_KUBECONFIG)" "$FAKE_LOG"
  assert_success
}

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# THEN the dashboard views are applied with the admin login before the charts are installed
@test "given a test branch with a chart change, when the pipeline runs, then the dashboard views are applied with the admin login before the charts are installed" {
  # Arrange
  set_test_branch grafana-14.7.0
  stub_scan_result 0
  stub_install_result 0

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  run grep --extended-regexp --only-matching "^(kubectl --kubeconfig $PIPELINE_KUBECONFIG --context kind-calendar-notes apply --server-side --force-conflicts -k observability|helmfile .* sync)" "$FAKE_LOG"
  assert_line --index 0 "kubectl --kubeconfig $PIPELINE_KUBECONFIG --context kind-calendar-notes apply --server-side --force-conflicts -k observability"
  assert_line --index 1 --partial "helmfile"
}

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# AND a chart fails to install
# THEN the run fails
# AND main stays where it was
# AND the test branch is kept
@test "given a test branch with a chart change, when the pipeline runs and a chart fails to install, then the run fails and main stays where it was and the test branch is kept" {
  # Arrange
  before=$(git -C "$PLATFORM" rev-parse main)
  set_test_branch grafana-14.7.0
  stub_scan_result 0
  stub_install_result 1

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  assert_failure
  assert_output --partial 'FAILED: Install, at "Install the charts".'
  run git -C "$PLATFORM" rev-parse main
  assert_output "$before"
  run git -C "$PLATFORM" branch --show-current
  assert_output "test/grafana-14.7.0"
}

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# THEN the Gateway API definitions are applied with the admin login after the dashboard views and before the charts are installed
@test "given a test branch with a chart change, when the pipeline runs, then the Gateway API definitions are applied with the admin login after the dashboard views and before the charts are installed" {
  # Arrange
  set_test_branch traefik-43.2.0
  stub_scan_result 0
  stub_install_result 0

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  run grep --extended-regexp --only-matching "^(kubectl .* apply .*|helmfile .* sync)" "$FAKE_LOG"
  assert_line --index 0 --partial "-k observability"
  assert_line --index 1 "kubectl --kubeconfig $PIPELINE_KUBECONFIG --context kind-calendar-notes apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/standard-install.yaml"
  assert_line --index 2 --partial "helmfile"
}

# Feature: Off settings

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# THEN the observability stack is filled in with its off settings
@test "given a test branch with a chart change, when the pipeline runs, then the observability stack is filled in with its off settings" {
  # Arrange
  set_test_branch grafana-14.7.0
  stub_scan_result 0
  stub_install_result 0

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  assert_success
  run grep --fixed-strings "helmfile --quiet --helm-binary helm --file helmfile.d/20-observability.yaml.gotmpl --environment off template " "$FAKE_LOG"
  assert_success
}

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# AND the off settings leave parts running
# THEN the run fails, naming only the parts left running
# AND nothing is installed
@test "given a test branch with a chart change, when the pipeline runs and the off settings leave parts running, then the run fails naming only the parts left running and nothing is installed" {
  # Arrange
  set_test_branch grafana-14.7.0
  stub_scan_result 0
  stub_install_result 0
  stub_off_charts "kind: Deployment
metadata:
  name: prometheus-server
spec:
  replicas: 0
---
kind: StatefulSet
metadata:
  name: loki
spec:
  replicas: 1
  template:
    spec:
      nodeSelector:
        calendar-notes/stack: \"off\"
---
kind: Deployment
metadata:
  name: grafana
spec:
  template:
    spec: {}
---
kind: DaemonSet
metadata:
  name: fluent-bit
spec:
  template:
    spec: {}
---
kind: Service
metadata:
  name: grafana"

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  assert_failure
  assert_output --partial 'FAILED: Desired-state check, at "Check the off settings stop every part".'
  assert_line "Deployment/grafana"
  assert_line "DaemonSet/fluent-bit"
  refute_line "Deployment/prometheus-server"
  refute_line "StatefulSet/loki"
  refute_line "Service/grafana"
  refute_line "Deployment/fluent-bit"
  refute_line "DaemonSet/grafana"
  run grep --extended-regexp "^(kubectl .* apply|helmfile .* sync)" "$FAKE_LOG"
  assert_failure
}

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# AND an off settings file does not fill in
# THEN the run fails
# AND nothing is installed
@test "given a test branch with a chart change, when the pipeline runs and an off settings file does not fill in, then the run fails and nothing is installed" {
  # Arrange
  set_test_branch grafana-14.7.0
  stub_scan_result 0
  stub_install_result 0
  stub_off_result 1

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  assert_failure
  assert_output --partial 'FAILED: Desired-state check, at "Check the off settings stop every part".'
  run grep --extended-regexp "^(kubectl .* apply|helmfile .* sync)" "$FAKE_LOG"
  assert_failure
}

# Feature: Scan exceptions check

# GIVEN a test branch whose allow list was changed by hand
# WHEN the pipeline runs
# THEN the run fails, saying how to write the exception files from the decisions file
# AND nothing is installed
@test "given a test branch whose allow list was changed by hand, when the pipeline runs, then the run fails, saying how to write the exception files from the decisions file, and nothing is installed" {
  # Arrange
  set_test_branch grafana-14.7.0
  change_allow_list
  stub_scan_result 0
  stub_install_result 0

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  assert_failure
  assert_output --partial "Run ./scripts/exceptions.sh, and commit the files it writes."
  run grep --extended-regexp "^(kubectl .* apply|helmfile .* sync)" "$FAKE_LOG"
  assert_failure
}

# Feature: Third-party image scan

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# AND an image has a high finding that is not let through
# THEN the run fails
# AND nothing is installed
@test "given a test branch with a chart change, when the pipeline runs and an image has a high finding that is not let through, then the run fails and nothing is installed" {
  # Arrange
  set_test_branch grafana-14.7.0
  stub_scan_result 1
  stub_install_result 0

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  assert_failure
  run grep --extended-regexp "^(kubectl .* apply|helmfile .* sync)" "$FAKE_LOG"
  assert_failure
}

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# THEN each image is scanned with the allow list and the VEX file
@test "given a test branch with a chart change, when the pipeline runs, then each image is scanned with the allow list and the VEX file" {
  # Arrange
  set_test_branch grafana-14.7.0
  stub_scan_result 0
  stub_install_result 0

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  run grep --fixed-strings --line-regexp "trivy image --scanners vuln --severity HIGH,CRITICAL --exit-code 1 --ignorefile .trivyignore.yaml --vex vex.openvex.json quay.io/example/tool:1.0" "$FAKE_LOG"
  assert_success
}

# Feature: Moving main forward

# GIVEN a test branch with a chart change
# WHEN the pipeline runs
# THEN main moves forward to the changelog commit after the tested commit
# AND the test branch is deleted
# AND the folder is on main
@test "given a test branch with a chart change, when the pipeline runs, then main moves forward to the changelog commit after the tested commit and the test branch is deleted and the folder is on main" {
  # Arrange
  set_test_branch grafana-14.7.0
  stub_scan_result 0
  stub_install_result 0
  tested=$(git -C "$PLATFORM" rev-parse HEAD)

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  run git -C "$PLATFORM" rev-parse main^
  assert_output "$tested"
  run git -C "$PLATFORM" branch --list test/grafana-14.7.0
  assert_output ""
  run git -C "$PLATFORM" branch --show-current
  assert_output "main"
}

# Feature: Branch check

# GIVEN a change committed on a branch that is not a test branch
# WHEN the pipeline runs
# THEN it is refused
# AND nothing is installed
@test "given a change committed on a branch that is not a test branch, when the pipeline runs, then it is refused and nothing is installed" {
  # Arrange
  git -C "$PLATFORM" switch --quiet -c dev
  echo "# draft" >> "$PLATFORM/helmfile.d/20-observability.yaml.gotmpl"
  git -C "$PLATFORM" commit --quiet --all --message "Draft"
  stub_scan_result 0
  stub_install_result 0

  # Act
  run "$PLATFORM/scripts/pipeline.sh"

  # Assert
  assert_failure
  assert_output --partial 'This run is on "dev", not a test branch.'
  run grep --extended-regexp "^(kubectl .* apply|helmfile .* sync)" "$FAKE_LOG"
  assert_failure
}
