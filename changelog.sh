#!/bin/bash

# Get the latest tag
LATEST_TAG=$(git describe --tags --abbrev=0 2>/dev/null)

# Generate changelog header
echo "# Changelog" > CHANGELOG.md
echo "" >> CHANGELOG.md

if [ -z "$LATEST_TAG" ]; then
    # If no tags exist, show all commits
    echo "## All Commits" >> CHANGELOG.md
    echo "" >> CHANGELOG.md
    git log --oneline --decorate --pretty=format:"- %h %s" >> CHANGELOG.md
else
    # Show changes since last release
    echo "## Latest Changes (since $LATEST_TAG)" >> CHANGELOG.md
    echo "" >> CHANGELOG.md
    
    # Categorize commits
    echo "### New Features" >> CHANGELOG.md
    git log $LATEST_TAG..HEAD --oneline --grep="feat:" --decorate --pretty=format:"- %s" >> CHANGELOG.md || echo "None" >> CHANGELOG.md
    
    echo "" >> CHANGELOG.md
    echo "### Bug Fixes" >> CHANGELOG.md
    git log $LATEST_TAG..HEAD --oneline --grep="fix:" --decorate --pretty=format:"- %s" >> CHANGELOG.md || echo "None" >> CHANGELOG.md
    
    echo "" >> CHANGELOG.md
    echo "### Other Changes" >> CHANGELOG.md
    git log $LATEST_TAG..HEAD --oneline --grep="docs:\|chore:\|refactor:" --decorate --pretty=format:"- %s" >> CHANGELOG.md || echo "None" >> CHANGELOG.md
    
    echo "" >> CHANGELOG.md
    echo "### All Commits" >> CHANGELOG.md
    git log $LATEST_TAG..HEAD --oneline --decorate --pretty=format:"- %h %s" >> CHANGELOG.md
    
    # Show full history
    echo "" >> CHANGELOG.md
    echo "## Full History" >> CHANGELOG.md
    echo "" >> CHANGELOG.md
    git log --oneline --decorate --pretty=format:"- **%h** *%s* (%ad)" >> CHANGELOG.md
fi
