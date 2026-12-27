"""Run the packaged Sparkle framework against disposable local Glint bundles."""

from http.server import BaseHTTPRequestHandler, HTTPServer
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import threading


ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / ".build"
SCRATCH = BUILD / "update-qa"


class Feed(BaseHTTPRequestHandler):
    timeout = 10

    def do_GET(self):
        mime = {"/appcast.xml": "application/rss+xml", "/Glint.zip": "application/zip"}
        if self.path not in mime:
            self.send_error(404)
            return
        body = (self.server.root / self.path[1:]).read_bytes()
        self.server.requests.append(self.path)
        self.send_response(200)
        self.send_header("Content-Type", mime[self.path])
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def verify(work, archive=BUILD / "Glint.zip"):
    env = dict(os.environ, HOME=str(work), CFFIXED_USER_HOME=str(work), TMPDIR=str(work))

    def run(*cmd):
        subprocess.run(cmd, cwd=work, env=env, check=True, timeout=120)

    run("ditto", "-x", "-k", archive, "old")
    app = work / "old" / "Glint.app"
    frameworks = app / "Contents" / "Frameworks"
    run("codesign", "--verify", "--deep", "--strict", app)
    # A framework file in the ZIP alone cannot prove the optional updater was compiled in.
    for arch in ("arm64", "x86_64"):
        imports = subprocess.check_output(
            ["nm", "-arch", arch, "-u", app / "Contents/MacOS/Glint"], env=env, timeout=20
        )
        if b"_OBJC_CLASS_$_SPUStandardUpdaterController" not in imports.splitlines():
            raise RuntimeError(f"Missing Sparkle controller in {arch} executable")

    with (app / "Contents/Info.plist").open("rb") as plist:
        settings = plistlib.load(plist)
    for flag in ("SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction"):
        if settings.get(flag) is not True:
            raise RuntimeError(f"Packaged app needs {flag} enabled. Rebuild Glint.zip.")
    if bool(settings.get("SUFeedURL")) != bool(settings.get("SUPublicEDKey")):
        raise RuntimeError("Packaged app has incomplete update configuration")
    print("Both architectures include the updater and the signed feed requirements are enabled.", flush=True)

    run(
        "xcrun", "swiftc", ROOT / "scripts/updater-test/Probe.swift",
        "-warnings-as-errors", "-F", frameworks, "-Xlinker", "-rpath", "-Xlinker", frameworks,
        "-o", "probe",
    )

    with HTTPServer(("127.0.0.1", 0), Feed) as server:
        server.root, server.requests = work, []
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            run("./probe", str(server.server_port))
        finally:
            server.shutdown()
            thread.join()
        if server.requests != ["/appcast.xml"] * 3 + ["/Glint.zip", "/appcast.xml"]:
            raise RuntimeError(f"Unexpected requests: {server.requests}")


if __name__ == "__main__":
    SCRATCH.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=SCRATCH) as directory:
        verify(Path(directory))
    print("PASS signed loopback update probe")
