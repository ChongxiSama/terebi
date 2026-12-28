import argparse
import http.server
import os
import pathlib
import subprocess
import tempfile
import threading


class Origin(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.headers.get("Range") != "bytes=2-65537":
            self.send_error(416)
            return
        self.send_response(206)
        self.send_header("Content-Range", "bytes 2-65537/70000")
        self.send_header("Content-Length", "65536")
        self.end_headers()
        self.wfile.write(b"a" * 65536)


parser = argparse.ArgumentParser(description="Run standalone proxy tests or iOS regression tests.")
parser.add_argument("--suite", choices=("playback", "ios"), default="playback")
parser.add_argument("--destination", help="Explicit Xcode test destination, e.g. platform=iOS,id=DEVICE_UDID")
args = parser.parse_args()
root = pathlib.Path(__file__).resolve().parents[1]
if args.suite == "ios":
    if not args.destination:
        parser.error("--destination is required for iOS tests; no device is started automatically")
    subprocess.run([
        "xcodebuild", "test", "-project", str(root / "Terebi.xcodeproj"),
        "-scheme", "Terebi", "-destination", args.destination,
        "-parallel-testing-enabled", "NO", "-jobs", "1",
    ], check=True)
    raise SystemExit(0)

engine = root / "Terebi/Features/Player/Engine"
with tempfile.TemporaryDirectory() as folder, http.server.HTTPServer(("127.0.0.1", 0), Origin) as origin:
    executable = pathlib.Path(folder) / "PlaybackTests"
    cache_flags = ["-module-cache-path", str(pathlib.Path(folder) / "ModuleCache")]
    subprocess.run([
        "swiftc", *cache_flags, engine / "DASHProxyServer.swift", engine / "ISOBMFFIndex.swift",
        root / "Tests/PlaybackTests.swift", "-o", executable
    ], check=True)
    threading.Thread(target=origin.serve_forever, daemon=True).start()
    address = f"http://127.0.0.1:{origin.server_port}/media"
    subprocess.run([executable], env=dict(os.environ, TEST_MEDIA_URL=address), check=True, timeout=30)
    origin.shutdown()
