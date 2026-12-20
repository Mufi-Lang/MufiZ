# MufiZ Standard Library

The standard-library reference lists signatures and examples. Scripts can call core
functions such as `print`, `assert`, and `str` directly. Other functions are
available through their module exports.

```mufi
import json;
import collections as lists;
from matrix import eye;

var keys = lists.linked_list();
keys.push("name");
print(json.json_stringify(#{"name": "Mufi"}));
print(eye(2));
```

The built-in module registry lists math, collections, matrix, tensor, io,
types, utils, filesystem, path, time, network, json, serde, and symbolic. Functions support native
and WASI targets according to their module capabilities. Networking, for
example, provides URL utilities on both targets and HTTP on native builds.

Each module declares its exported functions with `registerExports`. Declare
a wrapper with `DefineFunction` from `src/stdlib_core.zig` to supply its name,
description, parameters, and return type. The same declarations serve
qualified imports, named imports, and CLI documentation.

## Filesystem

Import `filesystem` to work with UTF-8 files and directories.

| Function | Result |
| --- | --- |
| `read_text(path)` | File contents as a string. |
| `write_text(path, text)` | Atomically creates or replaces a file and returns `nil`. The parent directory must exist. |
| `exists(path)`, `is_file(path)`, `is_dir(path)` | Boolean. Missing paths return `false`. |
| `make_dir(path)` | Creates the directory and its missing parents and returns `nil`. |
| `list_dir(path)` | Linked list of immediate child names in filesystem order. |
| `stat(path)` | Map with `kind`, size in bytes as `size`, and Unix modification milliseconds as `mtime_ms`. The last symlink is reported as `symlink`. |
| `append_text(path, text)` | Appends UTF-8 text, creates the file if missing, and returns `nil`. |
| `copy_file(source, destination, overwrite?)` | Copies a file and returns `nil`. Pass `true` to allow replacement. |
| `rename(source, destination)` | Renames or moves a path on the same filesystem and returns `nil`. An existing destination can be replaced. |
| `remove_file(path)`, `remove_dir(path)` | Remove a file or an empty directory and return `nil`. |
| `walk_dir(path)` | Linked list of relative descendant paths in filesystem order. Symlinks appear as entries and are never traversed. Nesting is limited to 128 levels. |
| `temp_dir(parent?)` | Creates a unique directory and returns its path. The default parent is the working directory. Callers manage cleanup. |

Text operations are limited to 8 MiB. Invalid or inaccessible paths raise
typed diagnostics. Relative paths use the process working directory. On WASI,
filesystem access is limited to directories made available by the host.

## Paths

`path.join(first, ...)` joins components using the target's separator.
`path.parent(value)` returns the parent or `nil`. `path.basename(value)`
returns the last component, and `path.extension(value)` returns the last
extension including the dot, or an empty string. These functions operate
on strings without accessing the filesystem.

## Time

- `time.unix_ms()` returns Unix epoch milliseconds as a double.
- `time.monotonic_ms()` returns milliseconds from a monotonic clock as a
  double. Subtract two readings to measure elapsed time.
- `time.sleep_ms(milliseconds)` waits for a nonnegative integer number of
  milliseconds and returns `nil`. It blocks script execution during the wait.

- `time.format_iso8601(timestamp_ms)` formats whole Unix milliseconds as
  `YYYY-MM-DDTHH:MM:SS.mmmZ`.
- `time.parse_iso8601(text)` returns Unix milliseconds as a double. Use
  `YYYY-MM-DDTHH:MM:SS`, optionally one to three fractional digits after a
  decimal point, followed by `Z` or an offset such as `+05:30`.
- `time.utc_parts(timestamp_ms)` returns integer fields `year`, `month`, `day`,
  `hour`, `minute`, `second`, and `millisecond`.
- `time.from_utc_parts(parts)` requires `year`, `month`, and `day`. Omitted time
  fields default to zero. It returns Unix milliseconds as a double.

Calendar conversions support years 0001 through 9999, including dates before
1970. Invalid dates, leap seconds, and fractional-millisecond timestamps
raise typed diagnostics.

## Networking

Use `import network;` for HTTP requests and URL utilities.
You can alias the module with `import network as net;` or bind
one export with `from network import url_encode;`.

```mufi
import network;

var response = network.request("GET", "https://api.example.com/health", #{
    "headers": #{"Accept": "application/json"},
    "timeout_ms": 5000
});
print(response.get("status"));
print(response.get("body"));
```

`network.request(method, url, options?)` returns a hash map with an integer
`status`, a boolean `ok` that is true for 2xx responses, a string `body`,
and a `headers` map. Response header names are lowercase. Each value is a
linked list of strings in the order received, including when a header
appears only once. For example, `response.get("headers").get("set-cookie")`
returns the individual cookie header values, or `nil` when absent.
HTTP statuses such as 404 are returned normally. Invalid arguments,
transport failures, and responses larger than 1 MiB raise diagnostics.
`HEAD` returns an empty body. Redirects are returned to the caller as 3xx
responses.

The optional hash map accepts strings for `body`, `content_type`, and
`authorization`, a map of string names and values for `headers`, and a positive
integer for `timeout_ms`. Header names are compared case-insensitively.
Each request header may be set once, including those set through
`content_type` or `authorization`. The client manages framing and connection
headers such as `Content-Length` and `Host`. Authentication applies only to that
request.

The timeout defaults to 30,000 ms and covers connecting, sending the request,
and reading the full response, including its body. A request that exceeds
the deadline raises `HttpTimeout`. The
`http_get(url)`, `http_post(url, body)`, `http_put(url, body)`, and
`http_delete(url)` helpers return just the response body. POST and PUT
helpers send `Content-Type: application/json`.

HTTP requires a native build with networking enabled. Builds made with
`-Denable_net=false` and WASI builds report `NetworkUnavailable` for HTTP.
`parse_url`, `url_encode`, and `url_decode` work on both native and WASI.
`parse_url` leaves percent escapes intact. `url_decode` decodes such
escapes, rejects malformed escapes, and preserves literal plus signs.

### Build and resolve URLs

`url_with_query(url, params)` appends percent-encoded query parameters before
the fragment and preserves the existing query. Pass a hash map with string
values. A linked list of strings repeats the key in list order, and an empty
list adds no entries. The order of different keys follows hash-map iteration.

```mufi
var search = network.url_with_query("https://example.com/search#results",
    #{"q": "mufi lang"});
// https://example.com/search?q=mufi%20lang#results

var next = network.url_resolve("https://example.com/api/pages/1", "../pages/2");
// https://example.com/api/pages/2
```

`url_resolve(base, reference)` handles relative paths, alternate hosts,
absolute URLs, query-only references, and fragments. The base and resolved
URL must have a scheme and host. Both helpers work on native and WASI.

### Serve HTTP

```mufi
import network;

var server = network.http_listen(8080);
print("Listening at http://127.0.0.1:8080");

while (true) {
    var req = network.http_accept(server);
    if (req.get("path") == "/health") {
        network.http_respond(server, 200, "ok", #{"Content-Type": "text/plain"});
    } else {
        network.http_respond(server, 404, "Not found");
    }
}
```

- `http_listen(port, host?)` returns an integer listener handle. It binds to
  `127.0.0.1` by default. An explicit numeric IPv4 or IPv6 address selects
  another interface. Port zero asks the OS to choose a port, and
  `http_port(listener)` returns the actual bound port.
- `http_accept(listener)` blocks until it receives a request and returns
  `method`, `target`, `path`, `query`, `headers`, and `body`. The target remains
  unchanged. The path excludes the query, and the query is a raw string or
  `nil` when absent. Header names are lowercase, and repeated values are
  returned as lists.
- `http_respond(listener, status, body, headers?)` sends a final response and
  closes the client connection. The optional response headers are a map of
  strings. MufiZ sets framing headers and omits the response body for HEAD.
- `http_close(listener)` releases the listener and any pending client.
  MufiZ also releases listeners when the runtime shuts down.

Each listener handles one request at a time. Client reads and writes each
have a 10-second limit, headers are bounded at 16 KiB, and request bodies
are limited to 1 MiB. The server uses plain HTTP on native builds with
networking enabled.

#### Serve a site or JSON API

```mufi
import network;

var server = network.http_listen(8080);

while (true) {
    var req = network.http_accept(server);
    if (req.get("path") == "/health") {
        network.http_json(server, 200, #{"ready": true});
    } else {
        network.http_serve_file(server, "public", req.get("path"));
    }
}
```

Put an `index.html` file in `public/` and open `http://127.0.0.1:8080/`.
`http_html(listener, status, html)` sends a literal HTML string with a UTF-8
content type. `http_json(listener, status, value)` serializes data and sends an
`application/json` response.

`http_serve_file(listener, root, path)` serves GET and HEAD, selects a content
type from the extension, and serves `index.html` for paths ending in `/`.
Static serving requires filesystem support. It decodes path segments
without following symlinks under the configured root. Hidden files and paths outside the root receive 404. Files larger than
8 MiB receive 413, and methods other than GET and HEAD receive 405.

#### Render an HTML template

Save a developer-authored HTML file such as `views/home.html`:

```html
<!doctype html>
<h1>{{ title }}</h1>
<p>{{ count }} items</p>
```

After accepting a request, render it with a hash map of values:

```mufi
network.http_render(server, 200, "views/home.html", #{
    "title": "Mufi & Zig",
    "count": 3
});
```

`http_render(listener, status, template_path, data)` reads the template relative
to the process's working directory and sends a UTF-8 HTML response. Use
`{{ name }}` placeholders in ordinary HTML text. Strings are HTML-escaped,
numbers and booleans are printed as text, and `nil` renders as empty text.
Missing values raise `MissingTemplateValue` and identify the missing name.
Placeholders in attributes, comments, and raw-text elements are rejected.
Templates are limited to 1 MiB and rendered output to 4 MiB.

### Declare a module's exports

Each built-in module lists its public functions in its own register function.
Add a function to that module's export list to make it visible in the CLI
stdlib docs and available through qualified and named imports. The central
module registry maps module names to registration functions and may supply
non-callable namespace members such as math constants.

Namespace imports expose their own module members. Named imports bind the
requested function. Core functions are available at startup.
