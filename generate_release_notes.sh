#!/bin/bash

# Usage: ./generate_release_notes.sh <version>
# Example: ./generate_release_notes.sh v0.11.0

if [ -z "$1" ]; then
    echo "Error: Please provide a version number"
    echo "Usage: $0 <version>"
    exit 1
fi

VERSION=$1

# Get the previous version tag
PREV_VERSION=$(git tag -l --sort=-v:refname | grep -A1 "^$VERSION$" | tail -n1)

if [ -z "$PREV_VERSION" ]; then
    # If this is the first version, use all history
    PREV_VERSION=$(git rev-list --max-parents=0 HEAD)
fi

echo "Generating release notes for $VERSION (since $PREV_VERSION)..."

# Create the release notes file
echo "# Release Notes for $VERSION" > "ReleaseNotes/${VERSION}.md"
echo "" >> "ReleaseNotes/${VERSION}.md"
echo "- Started on $(date +%B\ %d\,\ %Y)" >> "ReleaseNotes/${VERSION}.md"
echo "- Released on ???" >> "ReleaseNotes/${VERSION}.md"
echo "" >> "ReleaseNotes/${VERSION}.md"

# New Features
echo "## New Features" >> "ReleaseNotes/${VERSION}.md"
git log ${PREV_VERSION}..${VERSION} --oneline --grep="feat:" --pretty=format:"- %s" >> "ReleaseNotes/${VERSION}.md" 2>/dev/null || echo "None" >> "ReleaseNotes/${VERSION}.md"

# Bug Fixes
echo "" >> "ReleaseNotes/${VERSION}.md"
echo "## Bug Fixes" >> "ReleaseNotes/${VERSION}.md"
git log ${PREV_VERSION}..${VERSION} --oneline --grep="fix:" --pretty=format:"- %s" >> "ReleaseNotes/${VERSION}.md" 2>/dev/null || echo "None" >> "ReleaseNotes/${VERSION}.md"

# Other Changes
echo "" >> "ReleaseNotes/${VERSION}.md"
echo "## Other Changes" >> "ReleaseNotes/${VERSION}.md"
git log ${PREV_VERSION}..${VERSION} --oneline --grep="docs:\|chore:\|refactor:" --pretty=format:"- %s" >> "ReleaseNotes/${VERSION}.md" 2>/dev/null || echo "None" >> "ReleaseNotes/${VERSION}.md"

echo "Release notes generated at ReleaseNotes/${VERSION}.md"
