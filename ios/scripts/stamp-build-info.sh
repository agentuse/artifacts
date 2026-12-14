#!/bin/sh
# Build phase: write the git branch and commit this build came from into the
# built Info.plist, so Settings can show what's installed. A build from a
# branch missing finished work once dropped Command-R unnoticed (2026-12-14).
set -eu
repo=$(git -C "$SRCROOT" rev-parse --show-toplevel 2>/dev/null) || repo=""
branch=unknown
commit=unknown
if [ -n "$repo" ]; then
  branch=$(git -C "$repo" rev-parse --abbrev-ref HEAD)
  commit=$(git -C "$repo" rev-parse --short HEAD)
  if [ -n "$(git -C "$repo" status --porcelain --untracked-files=no)" ]; then commit="$commit+changes"; fi
fi
plist="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
for key in ArtifactsBuildBranch ArtifactsBuildCommit; do
  /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" >/dev/null 2>&1 || true
done
/usr/libexec/PlistBuddy -c "Add :ArtifactsBuildBranch string $branch" "$plist"
/usr/libexec/PlistBuddy -c "Add :ArtifactsBuildCommit string $commit" "$plist"
