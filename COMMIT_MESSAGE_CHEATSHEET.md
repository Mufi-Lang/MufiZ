# MufiZ Commit Message Cheat Sheet

## 🎯 The Secret to Amazing Release Notes

**Just add one of these prefixes to your commit messages:**

```
feat:    New feature for users
fix:     Bug fix for users  
docs:    Documentation changes
refactor: Code refactoring (no functional changes)
chore:   Maintenance tasks
perf:    Performance improvements
test:    Adding or fixing tests
```

## 📝 Before vs. After Examples

### ❌ Before (what creates empty release notes):
```bash
git commit -m "Add tensor support"
git commit -m "Fix io reader bug"
git commit -m "Update documentation"
```

### ✅ After (what creates rich release notes):
```bash
git commit -m "feat: add tensor support"
git commit -m "fix: io reader bug"
git commit -m "docs: update documentation"
```

## 🔧 Quick Reference

| Prefix | When to Use | Example |
|--------|-------------|---------|
| `feat:` | New user-facing features | `feat: add matrix multiplication` |
| `fix:` | Bug fixes for users | `fix: memory leak in garbage collector` |
| `docs:` | Documentation changes | `docs: add tensor usage guide` |
| `refactor:` | Code restructuring | `refactor: improve matrix indexing logic` |
| `chore:` | Build/config changes | `chore: update to zig 0.16` |
| `perf:` | Performance improvements | `perf: optimize tensor operations with SIMD` |
| `test:` | Test-related changes | `test: add tensor unit tests` |

## 🚀 Common Patterns

### Feature Development:
```bash
git commit -m "feat: add tensor creation API"
git commit -m "feat: implement tensor indexing"
git commit -m "feat: add element-wise operations"
```

### Bug Fixing:
```bash
git commit -m "fix: tensor memory alignment issue"
git commit -m "fix: matrix multiplication overflow"
git commit -m "fix: REPL variable persistence bug"
```

### Maintenance:
```bash
git commit -m "chore: update dependencies"
git commit -m "chore: clean up build artifacts"
git commit -m "chore: add gitignore patterns"
```

### Documentation:
```bash
git commit -m "docs: add tensor tutorial"
git commit -m "docs: update README with installation instructions"
git commit -m "docs: fix typo in matrix documentation"
```

## 💡 Pro Tips

1. **Be specific**: `feat: add tensor support` is better than `feat: add stuff`
2. **Use imperative mood**: "add feature" not "added feature" or "adds feature"
3. **Keep it short**: First line < 72 characters
4. **Add details in body** (optional):
   ```bash
   git commit -m "feat: add tensor support" -m "
   - Added tensor creation with tensor() function
   - Implemented indexing with tensor[index] syntax
   - Added element-wise operations (+, -, *, /)
   "
   ```

## 🎯 Result

**Empty Release Notes:**
```markdown
## New Features
None

## Bug Fixes
None

## Other Changes
None
```

**Rich Release Notes:**
```markdown
## New Features
- add tensor support
- implement matrix multiplication
- add 55+ mathematical functions

## Bug Fixes
- tensor memory alignment issue
- matrix multiplication overflow
- REPL variable persistence bug

## Other Changes
- update to zig 0.16
- add tensor unit tests
- improve matrix documentation
```

## 📚 Remember

- **No prefix** = Goes to "Other Changes" or gets missed
- **Wrong prefix** = Still gets categorized (just in wrong section)
- **Can edit later** = Always can manually tweak generated notes
- **Start small** = Even 50% adoption makes big difference

**Just add `feat:`, `fix:`, or `docs:` to your commit messages and watch your release notes come to life! 🎉**