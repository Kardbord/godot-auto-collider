#!/bin/bash

set -eo pipefail

pushd "$(dirname "${BASH_SOURCE[0]}")/.." >/dev/null

GODOT_CMD="${GODOT_BIN:-}"
if [[ -z "${GODOT_CMD}" ]]; then
  if command -v godot &>/dev/null; then
    GODOT_CMD="godot"
  fi
fi

if [[ -n "${GODOT_CMD}" ]]; then
  echo "-- Running tests via ${GODOT_CMD} (headless)"
  "${GODOT_CMD}" --headless --path . --import
  "${GODOT_CMD}" --headless --path . -s -d res://addons/gut/gut_cmdln.gd

  [[ -d reports ]] && touch ./reports/.gdignore
else
  echo "-- WARNING: no Godot binary found (set GODOT_BIN or add 'godot' to PATH); skipping GdUnit4 tests" >&2
fi
