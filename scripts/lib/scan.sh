# shellcheck shell=bash
: "${trivy:?}"

image_findings() {
  local image=$1
  shift
  "$trivy" image --scanners vuln --severity HIGH,CRITICAL "$@" "$image"
}
