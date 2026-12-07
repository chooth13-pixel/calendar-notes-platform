#!/usr/bin/env bats
# Behavioral tests for stack.sh: each test runs the whole script with a mock kubectl, which records each call and lists the stack's parts as the test sets them. They check turning the stack off and on, turning on a stack that is already on, and a run with no admin login. The layout follows TESTS.md.

load helpers

setup() {
  use_fakes
  export PIPELINE_KUBECONFIG="$BATS_TEST_TMPDIR/admin-login"
  export STACK="$BATS_TEST_DIRNAME/../stack.sh"
  export KUBECTL_CALL="kubectl --kubeconfig $PIPELINE_KUBECONFIG --context kind-calendar-notes --namespace calendar-notes"
}

# Feature: Off

# GIVEN a running stack
# WHEN the stack is turned off
# THEN each running part's pod count is saved on it
# AND each running part is scaled to zero
# AND the log collector gets a node rule that no node matches
@test "given a running stack, when the stack is turned off, then each running part's pod count is saved on it and each running part is scaled to zero and the log collector gets a node rule that no node matches" {
  # Arrange
  stub_stack_parts "Deployment/prometheus-server 1" "Deployment/grafana 2" "StatefulSet/loki 1"

  # Act
  run "$STACK" off

  # Assert
  assert_success
  run grep --fixed-strings --line-regexp "$KUBECTL_CALL get deployments,statefulsets --selector app.kubernetes.io/instance in (prometheus,trivy-operator,trivy-server,grafana,loki) --output jsonpath={range .items[*]}{.kind}/{.metadata.name} {.spec.replicas}{\"\\n\"}{end}" "$FAKE_LOG"
  assert_success
  run grep --fixed-strings --invert-match " get " "$FAKE_LOG"
  assert_line "$KUBECTL_CALL annotate --overwrite Deployment/prometheus-server calendar-notes/replicas=1"
  assert_line "$KUBECTL_CALL scale Deployment/prometheus-server --replicas=0"
  assert_line "$KUBECTL_CALL annotate --overwrite Deployment/grafana calendar-notes/replicas=2"
  assert_line "$KUBECTL_CALL scale Deployment/grafana --replicas=0"
  assert_line "$KUBECTL_CALL annotate --overwrite StatefulSet/loki calendar-notes/replicas=1"
  assert_line "$KUBECTL_CALL scale StatefulSet/loki --replicas=0"
  assert_line "$KUBECTL_CALL patch daemonset/fluent-bit --type merge --patch {\"spec\":{\"template\":{\"spec\":{\"nodeSelector\":{\"calendar-notes/stack\":\"off\"}}}}}"
}

# Feature: On

# GIVEN a stack that was turned off
# WHEN the stack is turned on
# THEN each part is scaled back to its saved pod count
# AND each part's saved count is removed
# AND the log collector's parking node rule is removed
@test "given a stack that was turned off, when the stack is turned on, then each part is scaled back to its saved pod count and each part's saved count is removed and the log collector's parking node rule is removed" {
  # Arrange
  stub_stack_parts "Deployment/prometheus-server 1" "Deployment/grafana 2" "StatefulSet/loki 1"

  # Act
  run "$STACK" on

  # Assert
  assert_success
  run grep --fixed-strings --invert-match " get " "$FAKE_LOG"
  assert_line "$KUBECTL_CALL scale Deployment/prometheus-server --replicas=1"
  assert_line "$KUBECTL_CALL annotate Deployment/prometheus-server calendar-notes/replicas-"
  assert_line "$KUBECTL_CALL scale Deployment/grafana --replicas=2"
  assert_line "$KUBECTL_CALL annotate Deployment/grafana calendar-notes/replicas-"
  assert_line "$KUBECTL_CALL scale StatefulSet/loki --replicas=1"
  assert_line "$KUBECTL_CALL annotate StatefulSet/loki calendar-notes/replicas-"
  assert_line "$KUBECTL_CALL patch daemonset/fluent-bit --type merge --patch {\"spec\":{\"template\":{\"spec\":{\"nodeSelector\":{\"calendar-notes/stack\":null}}}}}"
}

# Feature: Login

# GIVEN no admin login in PIPELINE_KUBECONFIG
# WHEN the stack is turned off
# THEN the script fails with a message naming the setting
# AND nothing in the cluster is called
@test "given no admin login in PIPELINE_KUBECONFIG, when the stack is turned off, then the script fails with a message naming the setting and nothing in the cluster is called" {
  # Arrange
  unset PIPELINE_KUBECONFIG
  stub_stack_parts "Deployment/grafana 1"

  # Act
  run "$STACK" off

  # Assert
  assert_failure
  assert_output "PIPELINE_KUBECONFIG is not set. See the Pipeline section of README.md."
  run cat "$FAKE_LOG"
  assert_output ""
}
