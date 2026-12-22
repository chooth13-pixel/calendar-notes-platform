#!/usr/bin/env bash
# Use it as: ./scripts/chart-images.sh

set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

readonly helm="${HELM:-helm}"
readonly helmfile="${HELMFILE:-helmfile}"
readonly yq="${YQ:-yq}"

source scripts/lib/images.sh

check_tool() {
  local name=$1 path=$2 setting=$3
  command -v "$path" > /dev/null && return 0
  echo "$name was not found at \"$path\". Install it, or name it in $setting." >&2
  return 1
}

print_tree() {
  local images=$1
  IMAGES="$images" "$yq" -n '
    strenv(IMAGES)
    | split("\n")
    | map(select(. != "") | split(" "))
    | sort_by(.[1])
    | group_by(.[1] + " " + .[2])
    | .[]
    | (map(.[0]) | sort) as $images
    | ["┬ " + .[0][1] + " " + .[0][2]]
      + ($images[:-1] | map("├─ " + .))
      + ["└─ " + $images[-1]]
    | .[]
  '
}

main() {
  check_tool helm "$helm" HELM && check_tool helmfile "$helmfile" HELMFILE && check_tool yq "$yq" YQ || exit 1
  local images
  images=$(images_with_charts) || exit 1
  print_tree "$images"
}

trap 'exit 130' INT
main
