#!/usr/bin/env bash
# Vérifie tous les charts avec helm lint (à lancer avant chaque push).
set -e
for chart in charts/*/; do
  [ "$(basename "$chart")" = "fleetman-lib" ] && continue
  helm dependency build "$chart" > /dev/null
  helm lint "$chart"
done
