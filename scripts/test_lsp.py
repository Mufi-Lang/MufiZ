"""Exercise the native or WASI MufiZ language server over stdio."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Timer
import unittest


class LanguageServerTest(unittest.TestCase):
    def test_editor_session(self):
        for markdown in (False, True):
            with self.subTest(markdown=markdown):
                self.run_editor_session(markdown)

    def run_editor_session(self, markdown):
        with tempfile.TemporaryDirectory(prefix="mufi lsp ") as directory:
            root = Path(directory)
            (root / "helper.mufi").write_text(
                '/// Doubles **x**.\n'
                '///\n'
                '/// ```mufi\n'
                '///     print twice(2);\n'
                '/// ```\n'
                'pub fun twice(x) { return x * 2; }\nfun private() {}\n',
                encoding="utf-8",
            )
            command = [BINARY]
            if BINARY.endswith(".wasm"):
                command = ["wasmtime", "run", "--dir", str(root), BINARY]
            process = subprocess.Popen(
                [*command, "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE
            )
            timeout = Timer(15, process.kill)
            timeout.start()
            try:
                self.exercise(process, root, markdown)
                self.assertEqual(process.wait(timeout=5), 0)
            finally:
                timeout.cancel()
                if process.poll() is None:
                    process.kill()
                    process.wait()
                process.stdin.close()
                process.stdout.close()

    def exercise(self, process, root, markdown):
        def send(method, params=None, id=None):
            message = {"jsonrpc": "2.0", "method": method}
            if params is not None:
                message["params"] = params
            if id is not None:
                message["id"] = id
            body = json.dumps(message).encode()
            process.stdin.write(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
            process.stdin.flush()

        def receive():
            header = process.stdout.readline()
            self.assertTrue(header.startswith(b"Content-Length:"), header)
            length = int(header.split(b":", 1)[1])
            self.assertEqual(process.stdout.readline(), b"\r\n")
            return json.loads(process.stdout.read(length))

        def diagnostics(version=None):
            notification = receive()
            self.assertEqual(notification["method"], "textDocument/publishDiagnostics")
            if version is not None:
                self.assertEqual(notification["params"]["version"], version)
            return notification["params"]["diagnostics"]

        def open_document(path, text):
            document = {"uri": path.as_uri()}
            send("textDocument/didOpen", {"textDocument": {
                **document, "languageId": "mufi", "text": text, "version": 1,
            }})
            return document

        def definition(line, character):
            send("textDocument/definition", {
                "textDocument": document,
                "position": {"line": line, "character": character},
            }, id="definition")
            reply = receive()
            self.assertEqual(reply["id"], "definition")
            return reply["result"]

        def completion(line, character):
            send("textDocument/completion", {
                "textDocument": document,
                "position": {"line": line, "character": character},
            }, id="completion")
            reply = receive()
            self.assertEqual(reply["id"], "completion")
            items = reply["result"]
            self.assertEqual(len(items), len({item["label"] for item in items}))
            return {item["label"]: item for item in items}

        def inspect(method, line, character):
            send(f"textDocument/{method}", {
                "textDocument": document,
                "position": {"line": line, "character": character},
            }, id=method)
            reply = receive()
            self.assertEqual(reply["id"], method)
            return reply["result"]

        initialize = {"rootUri": root.as_uri()}
        if markdown:
            initialize["capabilities"] = {"textDocument": {
                "hover": {"contentFormat": ["markdown", "plaintext"]},
                "completion": {"completionItem": {"documentationFormat": ["markdown"]}},
            }}
        send("initialize", initialize, id=1)
        capabilities = receive()["result"]["capabilities"]
        self.assertTrue(capabilities["definitionProvider"])
        self.assertTrue(capabilities["hoverProvider"])
        self.assertIn("(", capabilities["signatureHelpProvider"]["triggerCharacters"])
        self.assertIn(".", capabilities["completionProvider"]["triggerCharacters"])
        self.assertTrue(capabilities["documentFormattingProvider"])
        send("initialized", {})
        # Studio sends project files as open buffers to its WASI server.
        if BINARY.endswith(".wasm"):
            path = root / "helper.mufi"
            open_document(path, path.read_text(encoding="utf-8"))
            self.assertEqual(diagnostics(1), [])
        source = (
            'import "helper.mufi" as helper;\n'
            'from "helper.mufi" import twice;\n'
            'print "😀"; print helper.twice(3);\n'
            'print twice(4);\n'
            'print helper.private();\n'
            'while (true) {}\n'
            'var incomplete =;'
        )
        document = open_document(root / "unsaved.mufi", source)
        reported = diagnostics(1)
        self.assertTrue(reported)
        self.assertEqual(reported[0]["range"]["start"]["line"], 6)
        self.assertNotIn("code", reported[0])
        code = reported[0]["data"]["code"]
        self.assertTrue(code)
        self.assertNotIn(code, reported[0]["message"])
        for line, character in ((1, 26), (2, 26), (3, 7)):
            result = definition(line, character)
            self.assertEqual(result["uri"], (root / "helper.mufi").as_uri())
            self.assertEqual(result["range"]["start"], {"line": 5, "character": 8})
        self.assertIsNone(definition(4, 14))

        members = completion(2, 25)
        self.assertEqual(set(members), {"twice"})
        self.assertEqual(members["twice"]["textEdit"], {
            "range": {"start": {"line": 2, "character": 25},
                      "end": {"line": 2, "character": 30}},
            "newText": "twice",
        })
        self.assertEqual(completion(3, 8)["twice"]["detail"], "twice(x)")
        self.assertEqual(set(completion(1, 27)), {"twice"})
        documentation = "Doubles **x**.\n\n```mufi\n    print twice(2);\n```"
        self.assertEqual(members["twice"]["documentation"],
                         {"kind": "markdown", "value": documentation} if markdown else documentation)
        header = "```mufi\ntwice(x)\n```" if markdown else "twice(x)"
        self.assertEqual(inspect("hover", 2, 27)["contents"], {
            "kind": "markdown" if markdown else "plaintext",
            "value": f"{header}\n\n{documentation}",
        })
        hints = inspect("signatureHelp", 2, 31)
        self.assertEqual(hints["signatures"][0]["label"], "twice(x)")
        self.assertEqual(hints["activeParameter"], 0)
        self.assertIsNone(inspect("signatureHelp", 2, 33))
        self.assertIsNone(inspect("hover", 4, 17))

        helper = {"uri": (root / "helper.mufi").as_uri()}
        updated_helper = "\n\npub fun twice(x) { return x; }"
        if BINARY.endswith(".wasm"):
            send("textDocument/didChange", {
                "textDocument": {**helper, "version": 2},
                "contentChanges": [{"text": updated_helper}],
            })
            self.assertEqual(diagnostics(2), [])
        else:
            open_document(root / "helper.mufi", updated_helper)
            self.assertEqual(diagnostics(1), [])
        self.assertEqual(definition(3, 7)["range"]["start"]["line"], 2)

        send("textDocument/didChange", {
            "textDocument": {**document, "version": 2},
            "contentChanges": [{"text": "var fixed = 1; while (true) {}"}],
        })
        self.assertEqual(diagnostics(2), [])
        send("textDocument/didChange", {
            "textDocument": {**document, "version": 3},
            "contentChanges": [{"text": "var fixed = 1\nprint fixed;"}],
        })
        errors = diagnostics(3)
        self.assertTrue(errors)
        message = errors[0]["message"]
        self.assertIn("2 | print fixed;", message)
        self.assertIn(" | ^", message)
        self.assertIn("1 + var fixed = 1;", message)
        self.assertIn("help:", message)
        send("textDocument/codeAction", {
            "textDocument": document, "range": errors[0]["range"],
            "context": {"diagnostics": errors},
        }, id="fix")
        reply = receive()
        self.assertEqual(reply["id"], "fix")
        change = reply["result"][0]["edit"]["documentChanges"][0]
        self.assertEqual(change["textDocument"], {**document, "version": 3})
        self.assertEqual(change["edits"][0]["newText"], ";")
        self.assertEqual(change["edits"][0]["range"]["start"], {"line": 0, "character": 13})
        unformatted = '// emoji 😀\nvar value=1+2; // keep this\n/# nested /# comment #/ #/'
        formatted = '// emoji 😀\nvar value = 1 + 2; // keep this\n/# nested /# comment #/ #/\n'
        for version, text in ((4, unformatted), (5, formatted)):
            send("textDocument/didChange", {
                "textDocument": {**document, "version": version},
                "contentChanges": [{"text": text}],
            })
            self.assertEqual(diagnostics(version), [])
            send("textDocument/formatting", {
                "textDocument": document,
                "options": {"tabSize": 4, "insertSpaces": True},
            }, id="format")
            reply = receive()
            self.assertEqual(reply["id"], "format")
            if version == 4:
                self.assertEqual(reply["result"], [{
                    "range": {"start": {"line": 0, "character": 0},
                              "end": {"line": 2, "character": len(unformatted.splitlines()[-1])}},
                    "newText": formatted,
                }])
            else:
                self.assertEqual(reply["result"], [])
        send("textDocument/didChange", {
            "textDocument": {**helper, "version": 3},
            "contentChanges": [{"text": "pub fun triple(x, y) { return x * y; }"}],
        })
        self.assertEqual(diagnostics(3), [])
        send("textDocument/didChange", {
            "textDocument": {**document, "version": 6},
            "contentChanges": [{"text": (
                'import "helper.mufi" as helper;\n'
                'import math as maths;\n'
                'fun outer(parameter) {\n'
                '    var local = 1;\n'
                '    { var hidden = 0; }\n'
                '    print ;\n'
                '    print helper.triple([1, 2], 3);\n'
                '    print maths.si;\n'
                '    // helper.\n'
                '    print "helper.";\n'
                '}\n'
                'print ;'
            )}],
        })
        diagnostics(6)
        visible = completion(5, 10)
        self.assertTrue({"parameter", "local", "helper", "return"} <= visible.keys())
        self.assertNotIn("hidden", visible)
        self.assertEqual(set(completion(6, 19)), {"triple"})
        hints = inspect("signatureHelp", 6, 31)
        self.assertEqual(hints["activeParameter"], 1)
        self.assertEqual(hints["signatures"][0]["parameters"], [{"label": "x"}, {"label": "y"}])
        self.assertEqual(inspect("signatureHelp", 6, 28)["activeParameter"], 0)
        sin = completion(7, 18)["sin"]
        self.assertTrue(sin["detail"].startswith("sin("))
        self.assertTrue(sin["documentation"])
        self.assertEqual(completion(8, 14), {})
        self.assertEqual(completion(9, 18), {})
        self.assertNotIn("local", completion(11, 6))
        send("textDocument/didChange", {
            "textDocument": {**document, "version": 7},
            "contentChanges": [{"text": (
                'import math as unused;\n'
                'fun demo() { var ignored = 1; return; print 2; }'
            )}],
        })
        warnings = diagnostics(7)
        self.assertEqual(len(warnings), 3)
        self.assertTrue(all(item["severity"] == 2 for item in warnings))
        self.assertEqual({item["data"]["code"] for item in warnings}, {
            "UNUSED_IMPORT", "UNUSED_VARIABLE", "UNREACHABLE_CODE",
        })
        variable_warning = next(item for item in warnings if item["data"]["code"] == "UNUSED_VARIABLE")
        send("textDocument/codeAction", {
            "textDocument": document, "range": variable_warning["range"],
            "context": {"diagnostics": [variable_warning]},
        }, id="rename-unused")
        reply = receive()
        self.assertEqual(reply["id"], "rename-unused")
        self.assertEqual(len(reply["result"]), 1)
        change = reply["result"][0]["edit"]["documentChanges"][0]
        self.assertEqual(change["textDocument"], {**document, "version": 7})
        self.assertEqual(change["edits"], [{"range": variable_warning["range"], "newText": "_ignored"}])

        send("textDocument/didChange", {
            "textDocument": {**document, "version": 8},
            "contentChanges": [{"text": "from math import sin, cos;\nprint cos(1);"}],
        })
        unused_import, = diagnostics(8)
        send("textDocument/codeAction", {
            "textDocument": document, "range": unused_import["range"],
            "context": {"diagnostics": [unused_import]},
        }, id="remove-unused")
        reply = receive()
        self.assertEqual(reply["id"], "remove-unused")
        self.assertEqual(len(reply["result"]), 1)
        self.assertEqual(reply["result"][0]["edit"]["documentChanges"][0]["edits"], [{
            "range": {"start": {"line": 0, "character": 17}, "end": {"line": 0, "character": 22}},
            "newText": "",
        }])
        send("textDocument/didChange", {
            "textDocument": {**document, "version": 9},
            "contentChanges": [{"text": "fun demo() { return; }"}],
        })
        self.assertEqual(diagnostics(9), [])
        send("textDocument/didClose", {"textDocument": document})
        self.assertEqual(diagnostics(), [])
        send("shutdown", id=2)
        self.assertIsNone(receive()["result"])
        send("exit")


if __name__ == "__main__":
    BINARY = sys.argv.pop(1) if len(sys.argv) > 1 else "zig-out/bin/mufiz"
    unittest.main()
