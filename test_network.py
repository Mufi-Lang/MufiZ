"""Exercise the native HTTP standard library against a loopback fixture."""

from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
from queue import Queue
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
from time import monotonic, sleep


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def respond(self, status, body, **headers):
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        for name, value in headers.items():
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self):
        if self.path == "/large":
            self.respond(200, b"x" * (1024 * 1024 + 1))
        elif self.path == "/found":
            self.respond(302, b"redirect", Location="/ready")
        elif self.path == "/headers":
            self.send_response(200)
            self.send_header("Content-Length", "0")
            self.send_header("X-Fixture", self.headers.get("X-Fixture", "missing"))
            self.send_header("Set-Cookie", "a=1")
            self.send_header("set-cookie", "b=2")
            self.end_headers()
        elif self.path == "/slow-head":
            sleep(3)
        elif self.path == "/slow-body":
            self.send_response(200)
            self.send_header("Content-Length", "2")
            self.end_headers()
            self.wfile.write(b"a")
            self.wfile.flush()
            sleep(3)
        elif self.path == "/ready":
            self.respond(200, b"ready")
        else:
            self.respond(404, b"missing")

    def do_HEAD(self):
        self.do_GET()

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.headers.get("Content-Type") != "text/plain" or self.headers.get("Authorization") != "Bearer fixture":
            self.respond(400, b"unexpected headers")
        else:
            self.respond(201, body)


def main():
    binary = Path(__file__).resolve().parent / "zig-out" / "bin" / ("mufiz.exe" if os.name == "nt" else "mufiz")
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server, TemporaryDirectory() as directory:
        thread = Thread(target=server.serve_forever)
        thread.start()
        try:
            url = f"http://127.0.0.1:{server.server_port}"
            path = Path(directory) / "network.mufi"

            def run(source):
                path.write_text(f'import network; var url = "{url}"; var uppercase_url = "{url.replace("http:", "HTTP:")}";\n{source}', encoding="utf-8")
                return subprocess.run(
                    [binary, "--diagnostics=json", "-r", path],
                    capture_output=True, text=True, timeout=10,
                )

            result = run('''
                assert(network.http_get(url + "/ready"), "ready");
                assert(network.http_get(uppercase_url + "/ready"), "ready");
                var missing = network.request("GET", url + "/missing");
                assert(missing.get("status"), 404);
                assert(missing.get("ok"), false);
                assert(missing.get("body"), "missing");
                var posted = network.request("POST", url, #{
                    "body": "message", "content_type": "text/plain",
                    "authorization": "Bearer fixture"
                });
                assert(posted.get("status"), 201);
                assert(posted.get("body"), "message");
                assert(posted.get("ok"), true);
                var redirect = network.request("GET", url + "/found");
                assert(redirect.get("status"), 302);
                assert(redirect.get("headers").get("location").get(0), "/ready");
                var head = network.request("HEAD", url + "/ready");
                assert(head.get("body"), "");
                assert(head.get("headers").get("content-length").get(0), "5");
                var headers = network.request("GET", url + "/headers", #{
                    "headers": #{"X-Fixture": "hello"}
                }).get("headers");
                assert(headers.get("x-fixture").get(0), "hello");
                assert(headers.get("set-cookie").len(), 2);
                assert(headers.get("set-cookie").get(0), "a=1");
                assert(headers.get("set-cookie").get(1), "b=2");
            ''')
            assert result.returncode == 0, result.stderr

            result = run('network.http_get(url + "/large");')
            assert result.returncode == 1, result
            assert json.loads(result.stderr)["error"] == "HttpResponseTooLarge", result.stderr

            for source, code in [
                ('network.request("GET", url, #{"timeout_ms": 0});', "INVALID_HTTP_TIMEOUT"),
                ('network.request("GET", url, #{"headers": #{"Content-Length": "8"}});', "INVALID_HTTP_HEADER"),
                ('network.request("GET", url, #{"headers": #{"accept": "text/plain", "Accept": "text/html"}});', "INVALID_HTTP_HEADER"),
            ]:
                result = run(source)
                assert result.returncode == 1, result
                assert json.loads(result.stderr)["diagnostics"][0]["code"] == code, result.stderr

            for route in ("/slow-head", "/slow-body"):
                start = monotonic()
                result = run(f'network.request("GET", url + "{route}", #{{"timeout_ms": 100}});')
                assert result.returncode == 1, result
                assert json.loads(result.stderr)["error"] == "HttpTimeout", result.stderr
                assert monotonic() - start < 2, "HTTP deadline did not interrupt the stalled connection"
        finally:
            server.shutdown()
            thread.join()


def read_server_port(process):
    ready = Queue()
    Thread(target=lambda: ready.put(process.stdout.readline()), daemon=True).start()
    line = ready.get(timeout=10)
    if not line:
        raise AssertionError(process.communicate(timeout=10)[1])
    port = int(line)
    assert port > 0
    return port


def check_server(binary):
    with TemporaryDirectory() as directory:
        project = Path(directory)
        public = project / "public"
        public.mkdir()
        (public / "index.html").write_text("<h1>Static page</h1>", encoding="utf-8")
        (public / "style.css").write_text("body { color: navy; }", encoding="utf-8")
        (project / "secret").write_text("outside the public root", encoding="utf-8")
        (public / "help").mkdir()
        (public / "help" / "index.html").write_text("<h1>Help</h1>", encoding="utf-8")
        if os.name != "nt":
            (public / "link.txt").symlink_to(project / "secret")
            (public / "outside").symlink_to(project, target_is_directory=True)
        (project / "page.html").write_text(
            '<!doctype html><script src="/app.js"></script><h1>{{ title }}</h1>'
            '<p>{{ count }} items | {{ featured }} | {{ empty }}!</p>',
            encoding="utf-8",
        )
        path = project / "server.mufi"
        path.write_text("""
            import network;
            var server = network.http_listen(0);
            print(network.http_port(server));
            var request = network.http_accept(server);
            assert(request.get("method"), "GET");
            assert(request.get("target"), "/health?verbose=1");
            assert(request.get("path"), "/health");
            assert(request.get("query"), "verbose=1");
            assert(request.get("body"), "");
            network.http_respond(server, 200, "ready", #{"Content-Type": "text/plain"});

            request = network.http_accept(server);
            assert(request.get("method"), "POST");
            var values = request.get("headers").get("x-fixture");
            assert(values.get(0), "one");
            assert(values.get(1), "two");
            network.http_respond(server, 201, request.get("body"));

            request = network.http_accept(server);
            assert(request.get("method"), "HEAD");
            network.http_respond(server, 200, "ready");

            request = network.http_accept(server);
            assert(request.get("query"), nil);
            network.http_html(server, 200, "<h1>Dynamic page</h1>");

            request = network.http_accept(server);
            network.http_json(server, 200, #{"ready": true});

            request = network.http_accept(server);
            network.http_render(server, 200, "page.html", #{
                "title": "<b>&",
                "count": 3,
                "featured": true,
                "empty": nil
            });

            var remaining = 8;
            while (remaining > 0) {
                request = network.http_accept(server);
                network.http_serve_file(server, "public", request.get("path"));
                remaining = remaining - 1;
            }
            network.http_close(server);
        """, encoding="utf-8")

        with subprocess.Popen(
            [binary, "--diagnostics=json", "-r", path],
            cwd=project, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        ) as process:
            try:
                port = read_server_port(process)

                client = HTTPConnection("127.0.0.1", port, timeout=5)
                try:
                    client.putrequest("POST", "/oversized")
                    client.putheader("Content-Length", str(1024 * 1024 + 1))
                    client.endheaders()
                    with client.getresponse() as response:
                        assert response.status == 413, response.status
                finally:
                    client.close()

                client = HTTPConnection("127.0.0.1", port, timeout=5)
                try:
                    client.request("GET", "/health?verbose=1")
                    with client.getresponse() as response:
                        assert response.status == 200
                        assert response.getheader("Content-Type") == "text/plain"
                        assert response.read() == b"ready"

                    client.putrequest("POST", "/echo")
                    client.putheader("Content-Length", "5")
                    client.putheader("X-Fixture", "one")
                    client.putheader("X-Fixture", "two")
                    client.endheaders(b"hello")
                    with client.getresponse() as response:
                        assert response.status == 201
                        assert response.read() == b"hello"

                    client.request("HEAD", "/health")
                    with client.getresponse() as response:
                        assert response.status == 200
                        assert response.getheader("Content-Length") == "5"
                        assert response.read() == b""

                    client.request("GET", "/dynamic")
                    with client.getresponse() as response:
                        assert response.status == 200
                        assert response.getheader("Content-Type") == "text/html; charset=utf-8"
                        assert response.read() == b"<h1>Dynamic page</h1>"

                    client.request("GET", "/api")
                    with client.getresponse() as response:
                        assert response.status == 200
                        assert response.getheader("Content-Type") == "application/json"
                        assert json.loads(response.read()) == {"ready": True}

                    client.request("GET", "/render")
                    with client.getresponse() as response:
                        assert response.status == 200
                        assert response.getheader("Content-Type") == "text/html; charset=utf-8"
                        assert response.read() == (
                            b'<!doctype html><script src="/app.js"></script>'
                            b"<h1>&lt;b&gt;&amp;</h1><p>3 items | true | !</p>"
                        )

                    client.request("GET", "/?v=1")
                    with client.getresponse() as response:
                        assert response.status == 200
                        assert response.getheader("Content-Type") == "text/html; charset=utf-8"
                        assert response.read() == b"<h1>Static page</h1>"

                    client.request("GET", "/style%2Ecss")
                    with client.getresponse() as response:
                        assert response.status == 200
                        assert response.getheader("Content-Type") == "text/css; charset=utf-8"
                        assert response.read() == b"body { color: navy; }"

                    client.request("GET", f"http://127.0.0.1:{port}/help/")
                    with client.getresponse() as response:
                        assert response.status == 200
                        assert response.read() == b"<h1>Help</h1>"

                    client.request("HEAD", "/style.css")
                    with client.getresponse() as response:
                        assert response.status == 200
                        assert response.getheader("Content-Length") == "21"
                        assert response.read() == b""

                    for target in ("/%2e%2e/secret", "/link.txt", "/outside/secret"):
                        client.request("GET", target)
                        with client.getresponse() as response:
                            assert response.status == 404
                            assert response.read() == b"Not found"

                    client.request("POST", "/")
                    with client.getresponse() as response:
                        assert response.status == 405
                        assert response.getheader("Allow") == "GET, HEAD"
                        response.read()
                finally:
                    client.close()
                _, errors = process.communicate(timeout=10)
                assert process.returncode == 0, errors
            finally:
                if process.poll() is None:
                    process.kill()


def check_template_errors(binary):
    with TemporaryDirectory() as directory:
        project = Path(directory)
        script = project / "server.mufi"
        script.write_text("""
            import network;
            var server = network.http_listen(0);
            print(network.http_port(server));
            network.http_accept(server);
            network.http_render(server, 200, "page.html", #{"tag": "script"});
        """, encoding="utf-8")
        for template, code, message in (
            ("<h1>{{ title }}</h1>", "MISSING_TEMPLATE_VALUE", "title"),
            ('<a href="{{ tag }}">click</a>', "INVALID_TEMPLATE_CONTEXT", "outside tags"),
            ("<script>{{ tag }}</script>", "INVALID_TEMPLATE_CONTEXT", "raw-text"),
            ("<{{ tag }}>dynamic tag", "INVALID_TEMPLATE_CONTEXT", "outside tags"),
            ("<div value=unquoted' > <script> ' >{{ tag }}</script>", "INVALID_TEMPLATE", "markup"),
        ):
            (project / "page.html").write_text(template, encoding="utf-8")
            with subprocess.Popen(
                [binary, "--diagnostics=json", "-r", script],
                cwd=project, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            ) as process:
                try:
                    port = read_server_port(process)
                    client = HTTPConnection("127.0.0.1", port, timeout=5)
                    try:
                        client.request("GET", "/")
                    finally:
                        client.close()
                    _, errors = process.communicate(timeout=10)
                    assert process.returncode == 1, errors
                    diagnostic = json.loads(errors)["diagnostics"][0]
                    assert diagnostic["code"] == code, diagnostic
                    assert message in diagnostic["message"], diagnostic
                finally:
                    if process.poll() is None:
                        process.kill()


if __name__ == "__main__":
    main()
    binary = Path(__file__).resolve().parent / "zig-out" / "bin" / ("mufiz.exe" if os.name == "nt" else "mufiz")
    check_server(binary)
    check_template_errors(binary)
