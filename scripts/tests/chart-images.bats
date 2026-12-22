#!/usr/bin/env bats

load helpers

setup() {
  use_fakes
  set_up_repo
}

# Feature: Image list

# GIVEN the charts run an image
# WHEN the script runs
# THEN it prints the chart with its version
# AND the image under it
@test "given the charts run an image, when the script runs, then it prints the chart with its version and the image under it" {
  # Arrange: the shared setup arranges everything.

  # Act
  run "$PLATFORM/scripts/chart-images.sh"

  # Assert
  assert_success
  assert_output $'┬ tool-chart 2.0\n└─ quay.io/example/tool:1.0'
}
