#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
work="$root/.build/recorder-xtool"
mode="${1:-build}"
case "$mode" in
  prepare|check|build|run) ;;
  *) echo "Usage: bash Tools/xtool.sh [prepare|check|build|run]" >&2; exit 2 ;;
esac
if [[ "$mode" == build || "$mode" == run ]]; then
  command -v xtool >/dev/null || { echo 'Install xtool first: https://xtool.sh/documentation/xtool/installation-linux/' >&2; exit 1; }
fi
version="$(awk -F'"' '/MARKETING_VERSION:/ {print $2; exit}' project.yml)"
build="$(awk -F'"' '/CURRENT_PROJECT_VERSION:/ {print $2; exit}' project.yml)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]] || { echo 'Unknown version in project.yml' >&2; exit 1; }
mkdir -p "$work"
# Only refresh generated inputs. Keep SwiftPM caches and previous build products.
for dir in App Core Engines; do
  if [[ -L "$work/$dir" ]]; then echo "Unexpected symlink: $dir" >&2; exit 1; fi
  rm -rf -- "$work/$dir"
  mkdir -p "$work/$dir"
done
cp App/*.swift "$work/App/"
cp Core/*.swift "$work/Core/"
cp -R Engines/Sources "$work/Engines/"
# xtool locates embedded binary frameworks by SwiftPM target name.
sed 's/"LlamaFramework"/"llama"/g' Engines/Package.swift > "$work/Engines/Package.swift"
cp Tools/xtool/{Package.swift,xtool.yml} "$work/"
cp App/Assets.xcassets/AppIcon.appiconset/AppIcon.png "$work/"
sed -e "s/@VERSION@/$version/g" -e "s/@BUILD@/$build/g" Tools/xtool/Info.plist.in > "$work/Info.plist"
cd "$work"
echo "Recorder Dev $version ($build) — $work"
case "$mode" in
  prepare) ;;
  check)
    swift package dump-package >/dev/null
    (cd Engines && swift package dump-package >/dev/null)
    swiftc -frontend -parse App/*.swift Core/*.swift Engines/Sources/*/*.swift
    ;;
  build) xtool dev build --ipa ;;
  run) xtool dev ;;
esac
