# Pair Syntax

### Pair Creation
```mufi
// Basic pair
var p1 = "key" => "value";

// With expressions
var p2 = (x + y) => (x * y);

// Nested pairs
var p3 = "outer" => ("inner" => val);
```

### Pair Access
```mufi
var pair = "name" => "Alice";
print(pair[0]);  // "name"
print(pair[1]);  // "Alice"
print(len(pair));  // 2
```

### Pairs Function
```mufi
var ht = #{"a": 1, "b": 2};
var pair_list = pairs(ht);
// pair_list is a linked list of pair objects
```

### Foreach with Pairs
```mufi
// Iterate over hash table using pairs
foreach (item in pairs(hash_table)) {
    print(item[0]);  // key
    print(item[1]);  // value
}

// Also works in foreach with vectors of pairs
var vec = {("a" => 1), ("b" => 2)};
foreach (pair in vec) {
    print(pair[0]);
}
```
