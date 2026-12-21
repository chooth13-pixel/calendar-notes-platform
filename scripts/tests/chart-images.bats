#!/usr/bin/env bats
# Behavioral tests for chart-images.sh: each test runs the whole script in a throwaway platform repo, with mock tools for helm and helmfile, and the real yq. The mock helmfile's charts run one image, quay.io/example/tool:1.0, from the chart tool-chart at version 2.0. They check the happy path: the image list it prints. The layout follows TESTS.md.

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
