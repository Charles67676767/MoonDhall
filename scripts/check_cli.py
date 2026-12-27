"""Exercise file/stdin/stdout CLI and real HTTP imports against local fixtures."""
from pathlib import Path
from urllib.parse import quote
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from tempfile import TemporaryDirectory
import json
import hashlib
import os
import subprocess
import threading
import ssl

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "scripts/moondhall.mjs"


def run(*args, data=None, env=None):
    return subprocess.run(["node", str(CLI), *map(str, args)], cwd=ROOT,
                          input=data, capture_output=True, timeout=30, env=env)


def require(result, expected=None):
    assert result.returncode == 0, result.stderr.decode("utf-8", errors="replace")
    if expected is not None:
        assert result.stdout.decode().strip() == expected
    return result.stdout.decode().strip()


def reject(result, message=None):
    assert result.returncode != 0
    assert not result.stdout
    if message:
        assert message in result.stderr.decode()


def main():
    count = 0
    require(run("json", "-e", "9007199254740993"), "9007199254740993"); count += 1
    require(run("json", "-", data=b"{ a = 1 }"), '{"a":1}'); count += 1
    require(run("json", "-e", "9223372036854775807 + 1"), "9223372036854775808"); count += 1
    require(run("check", "-e", r"\(x : Natural) -> x"), "(Natural -> Natural)"); count += 1
    for source in ["1 + True", '"unterminated', "if True then 1 else unknown", "NaN"]:
        reject(run("json", "-e", source)); count += 1
    for arguments in [("unknown",), ("json", "-e"), ("json", "--nonsense")]:
        reject(run(*arguments)); count += 1
    assert "Usage:" in require(run("--help")); count += 1
    reject(run("json", "-", data=b"\xff")); count += 1
    # Check actual text emitted by the CLI, not only its internal syntax tree.
    for source in [
        r'\(x : Text) -> "\${HOME} ${x} \${TAIL}"',
        r'\(x : Text) -> "quote \" slash \\\${HOME} ${x}\t\n"',
        "-0.0", "0.0", "{ value = -0.0 }",
        "List/length (let x = 0 in Bool)",
        r'\(f : Type -> Type) -> f (List Bool)',
        r'(\(p : True === True) -> 1) (assert : True === True)',
    ]:
        expected_type = require(run("check", "-e", source))
        expected_hash = require(run("hash", "-e", source))
        encoded = run("encode", "-e", source)
        assert encoded.returncode == 0, encoded.stderr
        outputs = [require(run("format", "-e", source)),
                   require(run("normalize", "-e", source)),
                   require(run("decode", "-", data=encoded.stdout))]
        for output in outputs:
            require(run("check", "-e", output), expected_type)
            require(run("hash", "-e", output), expected_hash)
            count += 1
    for file in ["examples/imports/main.dhall", "examples/polymorphic/config.dhall"]:
        expected = json.loads((ROOT / file).with_suffix(".json").read_text(encoding="utf-8"))
        actual = json.loads(require(run("json", ROOT / file)))
        assert actual == expected
        count += 1
    (ROOT / ".local").mkdir(exist_ok=True)
    with TemporaryDirectory(prefix="moondhall-test-", dir=ROOT / ".local") as directory:
        temp = Path(directory)
        os.environ["XDG_CACHE_HOME"] = str(temp / "standard-cache")
        os.environ["XDG_CONFIG_HOME"] = str(temp / "standard-config")
        os.environ.pop("DHALL_HEADERS", None)
        (temp / "value.dhall").write_text("{ port = 8080 }")
        (temp / "main.dhall").write_text("./value.dhall")
        require(run("json", temp / "main.dhall"), '{"port":8080}'); count += 1
        output = temp / "config.json"
        require(run("json", temp / "main.dhall", "-o", output), "")
        assert json.loads(output.read_text()) == {"port": 8080}; count += 1
        require(run("encode", temp / "main.dhall", "-o", temp / "value.dhallb"))
        assert (temp / "value.dhallb").read_bytes().startswith(b"\x82\x08")
        decoded = require(run("decode", temp / "value.dhallb"))
        require(run("json", "-e", decoded), '{"port":8080}'); count += 1
        (temp / "bad.dhall").write_text("{ port =\n  True + 1 }")
        reject(run("check", temp / "bad.dhall"), "bad.dhall:2:3"); count += 1
        (temp / "cycle.dhall").write_text("./cycle.dhall")
        reject(run("json", temp / "cycle.dhall"), "Import cycle"); count += 1
        (temp / "bad-import.dhall").write_text("./bad.dhall")
        reject(run("json", temp / "bad-import.dhall"), "Imported from"); count += 1
        require(run("json", "-e", "missing ? 7"), "7"); count += 1
        env = {**os.environ, "MOONDHALL_VALUE": "42"}
        for mode, expected in [("", "42"), (" as Text", '"42"'),
                               (" as Bytes", '"0x3432"'), (" as Location", '"MOONDHALL_VALUE"')]:
            require(run("json", "-e", "env:MOONDHALL_VALUE" + mode, env=env), expected)
            count += 1
        for source in ['"unterminated', 'True + 1']:
            (temp / "invalid.dhall").write_text(source)
            (temp / "fallback.dhall").write_text('./invalid.dhall ? 9')
            reject(run("json", temp / "fallback.dhall")); count += 1
        (temp / "invalid.dhall").write_bytes(b"\xff")
        reject(run("json", temp / "fallback.dhall")); count += 1

        (temp / "invalid.dhall").write_bytes(b"1" + b" " * 262144)
        reject(run("json", temp / "fallback.dhall"), "Import exceeds 256 KiB"); count += 1
        for name, replicas, debug in [("dev", 1, True), ("test", 2, True), ("prod", 4, False)]:
            target = temp / (name + ".json")
            require(run("json", ROOT / "examples/deploy" / (name + ".dhall"), "-o", target), "")
            assert json.loads(target.read_text()) == {
                "environment": name, "host": name + ".example.org", "replicas": replicas, "debug": debug}
            count += 1
        (temp / "bad-deploy.dhall").write_text('./service.dhall "prod" "4" False')
        (temp / "service.dhall").write_bytes((ROOT / "examples/deploy/service.dhall").read_bytes())
        reject(run("json", temp / "bad-deploy.dhall", "-o", temp / "bad.json"))
        assert not (temp / "bad.json").exists()
        count += 1

        (temp / "raw bytes.bin").write_bytes(b"\x00\xff")
        (temp / "raw.dhall").write_text('./"raw bytes.bin" as Bytes')
        require(run("json", temp / "raw.dhall"), '"0x00ff"'); count += 1
        require(run("json", "-e", "missing as Location"), '"Missing"'); count += 1
        require(run("json", "-e", 'Time/show 09:00:00.00000000000000000001'),
                '"09:00:00.00000000000000000001"'); count += 1

        requests = []
        header_observations = []
        mutable = {"body": b"42", "status": 200}
        path_cases = [
            ('./"child file.dhall"', "/paths/child%20file.dhall"),
            ('./"配置🌙.dhall"', "/paths/" + quote("配置🌙.dhall", safe="")),
            ('./"a?#%.dhall"', "/paths/a%3F%23%25.dhall"),
            ('./literal%20.dhall', "/paths/literal%2520.dhall"),
            ('../"parent file.dhall"', "/parent%20file.dhall"),
            ('./"dir space"/plain/"nested file.dhall"', "/paths/dir%20space/plain/nested%20file.dhall"),
            ('./"back\\slash.dhall"', "/paths/back%5Cslash.dhall"),
        ]
        routes = {f"/paths/case{i}": source.encode() for i, (source, _) in enumerate(path_cases)}
        routes.update({target: b"42" for _, target in path_cases})
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                requests.append(self.path)
                header_observations.append((self.path, self.headers.get("Test")))
                bodies = {"/root": b"./child", "/child": b"40 + 2", "/remote-env": b"env:MOONDHALL_SECRET"}
                bodies.update(routes)
                if self.path == "/empty":
                    self.send_response(204)
                    self.end_headers()
                    return
                if self.path == "/mutable":
                    self.send_response(mutable["status"])
                    self.send_header("Cache-Control", "no-store")
                    self.end_headers()
                    self.wfile.write(mutable["body"])
                    return
                if self.path == "/redirect":
                    self.send_response(302)
                    self.send_header("Location", "/root")
                    self.end_headers()
                    return
                if self.path in {"/with-header", "/inherited-header"} and self.headers.get("Test") == "example":
                    bodies.update({"/with-header": b"./inherited-header", "/inherited-header": b"True"})
                if self.path not in bodies:
                    self.send_response(404); self.end_headers(); return
                self.send_response(200)
                if self.path == "/cors-allowed":
                    self.send_header("Access-Control-Allow-Origin", "*")
                self.end_headers()
                self.wfile.write(bodies[self.path])
            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        url = "http://127.0.0.1:" + str(server.server_port)
        cache = temp / "cache"
        try:
            require(run("json", "-e", url + "/unavailable as Location", "--offline"),
                    json.dumps(url + "/unavailable"))
            assert requests == []; count += 1
            require(run("json", "-e", url + '/with-header using (toMap { Test = "example" })', "--no-cache"),
                    "true"); count += 1
            require(run("json", "-e", url + "/redirect", "--no-cache"), "42"); count += 1
            for i, (_, target) in enumerate(path_cases):
                before = len(requests)
                require(run("json", "-e", url + f"/paths/case{i}", "--no-cache"), "42")
                assert requests[before:] == [f"/paths/case{i}", target], requests[before:]
                count += 1
            require(run("json", "-e", url + "/paths/child%20file.dhall", "--no-cache"), "42"); count += 1
            (temp / "child file.dhall").write_text("42")
            (temp / "quoted.dhall").write_text('./"child file.dhall"')
            require(run("json", temp / "quoted.dhall"), "42"); count += 1
            authority = url.split("//", 1)[1]
            env = {**os.environ, "DHALL_HEADERS": 'toMap { ' + chr(96) + authority + chr(96)
                   + ' = toMap { Test = "example" } }'}
            require(run("json", "-e", url + '/with-header using (toMap { Test = "wrong" })',
                        "--no-cache", env=env), "true"); count += 1
            mutable_url = url + "/mutable"
            expression = mutable_url + " ? 9"
            require(run("json", "-e", expression, "--cache-dir", cache), "42"); count += 1
            mutable["body"] = b"43"
            require(run("json", "-e", expression, "--cache-dir", cache), "43"); count += 1
            # Legacy URL-only caches must never revive stale or unavailable imports.
            cache.mkdir(exist_ok=True)
            legacy = cache / (hashlib.sha256(mutable_url.encode()).hexdigest() + ".json")
            legacy.write_text(json.dumps({"url": mutable_url, "source": "42"}))
            mutable["status"] = 404
            before = requests.count("/mutable")
            require(run("json", "-e", expression, "--cache-dir", cache), "9")
            assert requests.count("/mutable") == before + 1; count += 1
            before = len(requests)
            require(run("json", "-e", expression, "--cache-dir", cache, "--offline"), "9")
            assert len(requests) == before; count += 1
            reject(run("json", "-e", mutable_url, "--cache-dir", cache, "--offline")); count += 1
            mutable["status"] = 200
            mutable["body"] = b"44"
            mutable_digest = require(run("hash", "-e", "44"))
            mutable_pinned = mutable_url + " sha256:" + mutable_digest
            require(run("json", "-e", mutable_pinned, "--cache-dir", cache), "44"); count += 1
            mutable["status"] = 404
            before = len(requests)
            require(run("json", "-e", mutable_pinned, "--cache-dir", cache, "--offline"), "44")
            assert len(requests) == before; count += 1
            require(run("json", "-e", mutable_pinned + " ? 9", "--no-cache"), "9"); count += 1
            requests.clear()
            digest = require(run("hash", "-e", "42"))
            semantic = temp / "semantic" / "dhall"
            semantic.mkdir(parents=True)
            encoded = run("encode", "-e", "42")
            assert encoded.returncode == 0
            (semantic / ("1220" + digest)).write_bytes(encoded.stdout)
            env = {**os.environ, "XDG_CACHE_HOME": str(semantic.parent)}
            require(run("json", "-e", "missing sha256:" + digest, "--offline", env=env), "42"); count += 1
            pinned = url + "/root sha256:" + digest
            require(run("json", "-e", pinned, "--cache-dir", cache), "42"); count += 1
            assert requests.count("/root") == 1 and requests.count("/child") == 1
            assert (cache / ("1220" + digest)).read_bytes() == encoded.stdout
            require(run("json", "-e", pinned, "--cache-dir", cache, "--offline"), "42")
            assert requests.count("/root") == 1 and requests.count("/child") == 1; count += 1
            wrong = require(run("hash", "-e", "43"))
            reject(run("json", "-e", url + "/root sha256:" + wrong, "--cache-dir", cache), "Integrity mismatch"); count += 1
            require(run("json", "-e", url + "/not-found ? 9", "--cache-dir", cache), "9"); count += 1
            reject(run("json", "-e", url + "/remote-env", "--cache-dir", cache), "cannot access environment"); count += 1
            require(run("json", "-e", url + "/not-cached ? 10", "--cache-dir", cache, "--offline"), "10"); count += 1
            # The real Node adapter must handle HTTPS and cross-origin policy too.
            key, cert = temp / "key.pem", temp / "cert.pem"
            subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                            "-days", "1", "-subj", "/CN=127.0.0.1",
                            "-addext", "subjectAltName=IP:127.0.0.1",
                            "-keyout", str(key), "-out", str(cert)], check=True, capture_output=True)
            tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            tls.load_cert_chain(cert, key)
            secure = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
            secure.socket = tls.wrap_socket(secure.socket, server_side=True)
            secure_thread = threading.Thread(target=secure.serve_forever, daemon=True)
            secure_thread.start()
            secure_url = "https://127.0.0.1:" + str(secure.server_port)
            trust = {**os.environ, "NODE_EXTRA_CA_CERTS": str(cert)}
            routes.update({"/cors-allowed": b"42", "/raw": b"\x00\xff",
                           "/invalid-utf8": b"\xff",
                           "/cross-allowed": (secure_url + "/cors-allowed").encode(),
                           "/cross-blocked": (secure_url + "/child").encode()})
            try:
                require(run("json", "-e", secure_url + "/root", env=trust), "42"); count += 1
                require(run("json", "-e", secure_url + "/child as Text", env=trust), '"40 + 2"'); count += 1
                require(run("json", "-e", secure_url + "/raw as Bytes", env=trust), '"0x00ff"'); count += 1
                require(run("json", "-e", secure_url + '/empty as Text ? "backup"', env=trust), '""'); count += 1
                require(run("json", "-e", secure_url + '/empty as Bytes', env=trust), '"0x"'); count += 1
                reject(run("json", "-e", secure_url + '/empty ? 9', env=trust)); count += 1
                routes["/too-large"] = b"1" + b" " * 262144
                reject(run("json", "-e", secure_url + "/too-large ? 9", env=trust), "Import exceeds 256 KiB"); count += 1
                reject(run("json", "-e", secure_url + "/invalid-utf8 ? 9", env=trust)); count += 1
                reject(run("json", "-e", secure_url + '/invalid-utf8 as Text ? "fallback"', env=trust)); count += 1
                require(run("json", "-e", secure_url + "/invalid-utf8 as Bytes", env=trust), '"0xff"'); count += 1
                for i, (_, target) in enumerate(path_cases):
                    before = len(requests)
                    require(run("json", "-e", secure_url + f"/paths/case{i}", env=trust), "42")
                    assert requests[before:] == [f"/paths/case{i}", target]
                    count += 1
                require(run("json", "-e", url + '/cross-allowed using (toMap { Test = "example" })',
                            env=trust), "42")
                assert header_observations[-1] == ("/cors-allowed", None); count += 1
                reject(run("json", "-e", url + "/cross-blocked", env=trust)); count += 1
                reject(run("json", "-e", secure_url + "/root")); count += 1
            finally:
                secure.shutdown(); secure.server_close(); secure_thread.join()
        finally:
            server.shutdown(); server.server_close(); thread.join()
    print("CLI integration: " + str(count) + " checks passed")


if __name__ == "__main__":
    main()
