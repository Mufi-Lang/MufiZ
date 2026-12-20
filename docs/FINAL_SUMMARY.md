# Build System, Grammar, and Pair Statements

## All Changes Made

### 1. Build System Refactoring (`build.zig`)
**Status**: ✅ Complete

- Simplified and made DRY with helper functions
- Removed docs and example build steps
- Created reusable functions for common patterns:
  - `createFeatureOptions()` / `createDebugOptions()`
  - `configureModule()`
  - `createStaticLibrary()` / `createSharedLibrary()` / `createExecutable()`
  - `createWasmExecutable()`
  - `setupRunStep()` / `setupTests()`

### 2. Grammar Accuracy (`docs/grammar.peg`, `docs/grammar.ebnf`)
**Status**: ✅ Complete

- Kept `ClassDecl` rules (classes ARE fully implemented)
- Maintained `class`, `self`, `super` keywords
- Grammar accurately reflects all language features
- Includes pair operator `=>` in Term expression

### 3. Pair Statement Support
**Status**: ✅ Complete

**Examples**:

1. **Simple Pairs**:
   ```mufi
   var p = "key" => "value";
   print(p[0]);  // key
   print(p[1]);  // value
   ```

2. **Nested Pairs**:
   ```mufi
   var nested = "outer" => ("inner" => 100);
   print(nested[1][0]);
   ```

3. **Pairs in Collections**:
   ```mufi
   var list = linked_list();
   push(list, "name" => "Alice");
   var first = nth(list, 0);
   ```

4. **Hash Table Iteration**:
   ```mufi
   foreach (pair in pairs(ht)) {
       print(pair[0]);
       print(pair[1]);
   }
   ```
