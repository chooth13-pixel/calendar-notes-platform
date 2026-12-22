# shellcheck shell=bash
: "${helmfile:?}" "${helm:?}" "${yq:?}"

render_charts() {
  "$helmfile" --quiet --helm-binary "$helm" template
}

chart_images() {
  local charts
  charts=$(render_charts) || return 1
  "$yq" eval --no-doc '.. | select(tag == "!!map" and has("image")) | .image | select(tag == "!!str")' - <<< "$charts" | sort -u
}

# Reason: yq drops the "# Source: <chart>/..." line Helm writes at the top of each document after the first, so sed turns it into a source_chart key first.
images_with_charts() {
  local charts releases sources
  charts=$(render_charts) || return 1
  releases=$("$helmfile" --quiet --helm-binary "$helm" list --output json) || return 1
  sources=$(sed -E 's@^# Source: ([^/]+)/.*$@source_chart: \1@' <<< "$charts")
  RELEASES="$releases" "$yq" eval --no-doc '
    (
      strenv(RELEASES)
      | from_json
      | map({
          "key": (.chart | sub("^.*/"; "")),
          "value": .version
        })
      | from_entries
    ) as $versions
    | select(tag == "!!map")
    | (.source_chart // "") as $chart
    | ..
    | select(tag == "!!map" and has("image"))
    | .image
    | select(tag == "!!str")
    | . + " " + $chart + " " + ($versions[$chart] // "")
  ' - <<< "$sources" | sort -u
}
