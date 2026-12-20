#!/bin/bash
# Check that both app bundles use the shared Xcode version settings.
set -eu
cd "$(dirname "$0")/.."
for platform in iOS macOS; do
    plist="Resources/$platform-Info.plist"
    test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = '$(MARKETING_VERSION)'
    test "$(plutil -extract CFBundleVersion raw "$plist")" = '$(CURRENT_PROJECT_VERSION)'
done
for setting in MARKETING_VERSION CURRENT_PROJECT_VERSION; do
    expected=$(awk -v key="$setting:" '$1 == key {gsub(/"/, "", $2); print $2}' project.yml)
    actual=$(awk -v key="$setting" '$1 == key {gsub(/[";]/, "", $3); print $3}' OpenFilmly.xcodeproj/project.pbxproj | sort -u)
    test -n "$expected" && test "$expected" = "$actual" || exit 1
done
