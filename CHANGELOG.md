# Changelog

Each release's changes, newest first. The pipeline adds a section for each release, built from the commit messages (see README.md, Commit messages).

## 2026-12-22 (a3aac79)

### Changed

- Set each script's globals at the top

## 2026-12-22 (fa3af03)

### Changed

- Trim comments and docs, and name functions for what they do

## 2026-12-21 (58a5e4f)

### Other

- Fix stray text, align docs with the code and set out long lists (docs)

## 2026-12-21 (aa9ad7d)

### Other

- Add the MIT license (chore)

## 2026-12-21 (69b7c7f)

### Other

- Fail the pipeline when a commit holds a secret (ci)

## 2026-12-21 (bde94d7)

### Other

- Rename the docs repo and describe the app as date-only (docs)

## 2026-12-21 (a6a16e4)

### Other

- Lint and format the bash scripts (ci)

## 2026-12-20 (672c2ab)

### Added

- Name each image's chart in the scan decisions

## 2026-12-19 (3e7cfd6)

### Other

- Review the scan exceptions (chore)

## 2026-12-18 (17345ce)

### Added

- Record each finding's title and description in the scan review

## 2026-12-18 (609ec74)

### Added

- Generate the scan exceptions from one decisions file

## 2026-12-18 (5d1f601)

### Added

- Add a scan review script

## 2026-12-18 (defbfa5)

### Other

- Add the project story to the README (docs)

## 2026-12-17 (3dcafaf)

### Other

- Finish the reason comments (docs)

## 2026-12-16 (fc8d06e)

### Other

- Start reason comments with "Reason: " (docs)

## 2026-12-15 (0491976)

### Changed

- Read YAML with yq instead of sed and awk

## 2026-12-14 (4afa82a)

### Added

- Route the live port through Traefik

## 2026-12-14 (e246385)

### Other

- Check a second run changes nothing (chore)

## 2026-12-14 (3d596f1)

### Added

- Install Traefik for https

## 2026-12-14 (c039275)

## 2026-12-13 (013ca1d)

### Added

- Switch the observability stack off and on with Helmfile

## 2026-12-07 (c1d1106)

### Fixed

- Give kube-state-metrics enough memory to stay up

## 2026-12-07 (e28dc04)

### Added

- Add a script to turn the observability stack off and on

## 2026-12-06 (e53f8d1)

### Added

- Check commit messages and keep a changelog
