# MufiZ Smart Changelog System

This document describes the smart changelog system for MufiZ, designed to automate and standardize the generation of changelogs and release notes.

## Overview

The system consists of two main components:

1. **`changelog.sh`**: Generates a comprehensive `CHANGELOG.md` file with categorized changes
2. **`generate_release_notes.sh`**: Creates structured release notes for specific versions

## Commit Message Guidelines

To get the most out of this system, follow these commit message conventions:

- **`feat:`**: For new features (e.g., "feat: add matrix multiplication")
- **`fix:`**: For bug fixes (e.g., "fix: memory leak in garbage collector")
- **`docs:`**: For documentation changes (e.g., "docs: update README")
- **`refactor:`**: For code refactoring (e.g., "refactor: improve matrix indexing")
- **`chore:`**: For maintenance tasks (e.g., "chore: update dependencies")

## Usage

### Generating the Main Changelog

Run the following command to generate or update `CHANGELOG.md`:

```bash
./changelog.sh
```

This will:
1. Create a categorized changelog since the last release
2. Show new features, bug fixes, and other changes separately
3. Include a full commit history

### Generating Release Notes

To generate release notes for a specific version:

```bash
./generate_release_notes.sh v0.11.0
```

This will:
1. Create `ReleaseNotes/v0.11.0.md`
2. Include all changes since the previous version
3. Categorize changes by type
4. Add release date placeholders

## Example Workflow

### 1. During Development

```bash
# Make changes and commit with appropriate prefixes
git commit -m "feat: add tensor support"
git commit -m "fix: memory alignment issue"
git commit -m "docs: update tensor documentation"
```

### 2. Preparing a Release

```bash
# Generate release notes for the new version
./generate_release_notes.sh v0.11.0

# Review and edit the generated release notes
nano ReleaseNotes/v0.11.0.md

# Update the release date in the file
# Commit the release notes
git add ReleaseNotes/v0.11.0.md
git commit -m "docs: add release notes for v0.11.0"

# Tag the release
git tag v0.11.0
git push origin v0.11.0
```

### 3. After Release

```bash
# Update the main changelog
./changelog.sh

# Commit the updated changelog
git add CHANGELOG.md
git commit -m "docs: update changelog"
git push
```

## Integration with GitHub Actions

For full automation, consider adding a GitHub Actions workflow to generate release notes automatically when tags are pushed:

```yaml
name: Generate Release Notes

on:
  push:
    tags:
      - 'v*'

jobs:
  generate-notes:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v2
      - name: Generate Release Notes
        run: |
          chmod +x generate_release_notes.sh
          ./generate_release_notes.sh ${GITHUB_REF#refs/tags/}
          git config --global user.name "GitHub Actions"
          git config --global user.email "actions@github.com"
          git add ReleaseNotes/${GITHUB_REF#refs/tags/}.md
          git commit -m "docs: add release notes for ${GITHUB_REF#refs/tags/}"
          git push
```

## File Structure

```
.
├── CHANGELOG.md              # Main changelog (auto-generated)
├── changelog.sh              # Changelog generation script
├── generate_release_notes.sh # Release notes generation script
└── ReleaseNotes/             # Directory for version-specific release notes
    ├── v0.10.0.md
    ├── v0.11.0.md
    └── ...
```

## Tips

1. **Consistent Commit Messages**: The more consistent your commit messages are with the prefixes, the better the categorization will be.

2. **Manual Editing**: Always review auto-generated files and make manual edits as needed, especially for release notes.

3. **Release Dates**: Remember to update the "Released on ???" placeholder in release notes when actually releasing.

4. **Tagging**: Make sure to tag your releases in Git for the system to work properly.

## Troubleshooting

- If no changes appear in categories, check that your commit messages use the correct prefixes.
- If you get "no tags" errors, make sure you have at least one Git tag in your repository.
- For complex release histories, you may need to manually specify the previous version tag.

## Future Enhancements

Potential improvements to this system:
- Add support for breaking changes detection
- Integrate with issue tracking (GitHub issues, JIRA, etc.)
- Generate statistics (number of commits, lines changed, etc.)
- Add contributor recognition
- Automate release date population
