#!/bin/sh
# Builds tests/sports_clip_hosts_tests.m as a Mac Catalyst binary (the
# resolver imports ApolloCommon.h, which pulls in UIKit), starts a local HTTP
# server that mimics the clip CDNs' answers, and runs the tests against it.
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/apollo-sports-clip-tests.XXXXXX")
server_pid=""
cleanup() {
    [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null || true
    rm -rf -- "$work"
}
trap cleanup EXIT HUP INT TERM

xcrun clang -target arm64-apple-ios15.0-macabi \
    -isysroot "$(xcrun --sdk macosx --show-sdk-path)" \
    -iframework "$(xcrun --sdk macosx --show-sdk-path)/System/iOSSupport/System/Library/Frameworks" \
    -fobjc-arc -fblocks -Wall -Werror -Wno-unused-function \
    -I "$repo_root/src" -framework Foundation -framework UIKit -framework CoreGraphics \
    "$repo_root/tests/sports_clip_hosts_tests.m" -o "$work/sports_clip_hosts_tests"

# /signed.mp4    403 to HEAD, 206 to a ranged GET (streamain's presigned S3 link)
# /norange.mp4   ignores Range: 200 with a 50 MB body dripped out slowly (squeelab)
# /missing.mp4   404      /forbidden.mp4   403
cat > "$work/server.py" <<'PY'
import http.server, socketserver, sys, time

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_HEAD(self):
        self.route(head=True)

    def do_GET(self):
        self.route(head=False)

    def route(self, head):
        if self.path == "/signed.mp4":
            if head:
                return self.reply(403)
            if self.headers.get("Range") == "bytes=0-1":
                self.send_response(206)
                self.send_header("Content-Type", "video/mp4")
                self.send_header("Content-Range", "bytes 0-1/1000")
                self.send_header("Content-Length", "2")
                self.end_headers()
                self.wfile.write(b"\x00\x00")
                return
            return self.reply(200, b"\x00" * 1000)
        if self.path == "/norange.mp4":
            total = 50 * 1024 * 1024
            self.send_response(200)
            self.send_header("Content-Type", "video/mp4")
            self.send_header("Content-Length", str(total))
            self.end_headers()
            if head:
                return
            try:
                for _ in range(total // 65536):
                    self.wfile.write(b"\x00" * 65536)
                    self.wfile.flush()
                    time.sleep(0.05)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return
        if self.path == "/forbidden.mp4":
            return self.reply(403)
        self.reply(404)

    def reply(self, code, body=b""):
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body and self.command != "HEAD":
            self.wfile.write(body)

class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True

server = Server(("127.0.0.1", 0), Handler)
with open(sys.argv[1], "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
PY

python3 -I "$work/server.py" "$work/port" &
server_pid=$!
i=0
while [ ! -s "$work/port" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$work/port" ] || { echo "test server did not start" >&2; exit 1; }

"$work/sports_clip_hosts_tests" "http://127.0.0.1:$(cat "$work/port")"
