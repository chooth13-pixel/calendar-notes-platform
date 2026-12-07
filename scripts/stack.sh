#!/usr/bin/env bash
#
# Turns the observability stack off and on in the real stack, to free memory while it isn't needed. Nothing is uninstalled, so the stored logs and numbers stay on their disks.
#
#   off: each of the stack's deployments and statefulsets that runs has its pod count saved on it, in the calendar-notes/replicas note, and is scaled to zero. The log collector, which runs one pod per node, gets a node rule that no node matches, so its pod goes away.
#   on:  each part with a saved pod count gets it back, and the note is removed. The log collector's node rule is removed. A part with no saved count is left as it is, so turning on a stack that is already on changes nothing.
#
# It uses the admin login in PIPELINE_KUBECONFIG, like the pipeline. The web app's own log reader, in calendar-notes-gitops, is not touched.
# Use it as: ./scripts/stack.sh off
# Use it as: ./scripts/stack.sh on
# Its script conventions are in SCRIPTS.md.

set -uo pipefail

# The kubectl to use. KUBECTL can name another one, such as a copy that is not on the PATH.
readonly kubectl="${KUBECTL:-kubectl}"

# The real cluster's admin login, as kind names it, and the namespace the stack runs in.
readonly context="kind-calendar-notes"
readonly namespace="calendar-notes"

# The stack's deployments and statefulsets, by their app.kubernetes.io/instance label, which is the release name in helmfile.yaml. The prometheus release includes kube-state-metrics. The trivy-operator release labels its scan server trivy-server instead, so that name is listed too.
readonly parts_selector="app.kubernetes.io/instance in (prometheus,trivy-operator,trivy-server,grafana,loki)"

# The note that keeps a part's pod count while the stack is off.
readonly count_note="calendar-notes/replicas"

# The log collector, and the node label of its parking rule, which no node has.
readonly collector="daemonset/fluent-bit"
readonly park_label="calendar-notes/stack"

# cluster: runs kubectl in the stack's namespace with the admin login.
# Use it as: cluster <kubectl arguments>
cluster() {
  local arguments=("$@")
  "$kubectl" --kubeconfig "$PIPELINE_KUBECONFIG" --context "$context" --namespace "$namespace" "${arguments[@]}"
}

# check_login: fails, with a message, when PIPELINE_KUBECONFIG names no admin login.
check_login() {
  [ -n "${PIPELINE_KUBECONFIG:-}" ] && return 0
  echo "PIPELINE_KUBECONFIG is not set. See the Pipeline section of README.md."
  return 1
}

# list_parts: prints each of the stack's deployments and statefulsets with one of its fields, as "<kind>/<name> <field>", one per line. A field it doesn't have prints as empty.
# Use it as: list_parts "<field's jsonpath>"
list_parts() {
  local field=$1
  cluster get deployments,statefulsets --selector "$parts_selector" --output "jsonpath={range .items[*]}{.kind}/{.metadata.name} {$field}{\"\\n\"}{end}"
}

# for_each_part: runs a function on each part that list_parts printed, with its field. It goes on past a part that fails, and fails at the end.
# Use it as: list_parts "<field>" | for_each_part <function>
for_each_part() {
  local action=$1 part field result=0
  while read -r part field; do "$action" "$part" "$field" || result=1; done
  return "$result"
}

# park_part: saves a running part's pod count in its note, then scales it to zero. A part already at zero is skipped, so the count it saved before is kept.
# Use it as: park_part "<kind>/<name>" <pod count>
park_part() {
  local part=$1 count=$2
  [ "${count:-0}" -gt 0 ] || return 0
  cluster annotate --overwrite "$part" "$count_note=$count" && cluster scale "$part" --replicas=0
}

# restore_part: gives a part back its saved pod count, then removes the note. A part with no saved count is skipped.
# Use it as: restore_part "<kind>/<name>" <saved pod count>
restore_part() {
  local part=$1 count=$2
  [ -n "$count" ] || return 0
  cluster scale "$part" --replicas="$count" && cluster annotate "$part" "$count_note-"
}

# switch_collector: sets the log collector's parking node rule, or removes it with null. A merge patch keeps the chart's own node rules.
# Use it as: switch_collector '"off"', or: switch_collector null
switch_collector() {
  local value=$1
  cluster patch "$collector" --type merge --patch "{\"spec\":{\"template\":{\"spec\":{\"nodeSelector\":{\"$park_label\":$value}}}}}"
}

# stack_off: parks every running part and the log collector.
stack_off() {
  list_parts ".spec.replicas" | for_each_part park_part || return 1
  switch_collector '"off"' && echo "The observability stack is off."
}

# stack_on: brings back every parked part and the log collector.
stack_on() {
  list_parts ".metadata.annotations.$count_note" | for_each_part restore_part || return 1
  switch_collector null && echo "The observability stack is on."
}

# usage: prints how to call the script, and fails.
usage() {
  echo "Use it as: ./scripts/stack.sh off, or: ./scripts/stack.sh on"
  return 1
}

check_login || exit 1
case "${1:-}" in
  off) stack_off ;;
  on) stack_on ;;
  *) usage ;;
esac
