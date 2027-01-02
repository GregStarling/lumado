"""Run the packaged Sparkle framework against disposable local Lumado bundles."""

import argparse
import base64
from http.server import BaseHTTPRequestHandler, HTTPServer
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import threading
import time


ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / ".build"
SCRATCH = BUILD / "update-qa"


class Feed(BaseHTTPRequestHandler):
    timeout = 10

    def do_GET(self):
        mime = {"/appcast.xml": "application/rss+xml", "/Lumado.zip": "application/zip"}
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


def rehearse_install(work, run):
    app = work / "old/Lumado.app"
    info = app / "Contents/Info.plist"
    identity = (work / "identity").read_text()
    settings = plistlib.loads(info.read_bytes())
    if not (identity.startswith("app.lumado.qa.") and settings["CFBundleIdentifier"] == identity
            and settings["CFBundleExecutable"] == "InstallProbe" and settings["CFBundleVersion"] == "1"
            and settings["LumadoProbeDirectory"] == str(work)):
        raise RuntimeError("Expected an isolated installer host")
    # LaunchServices must own the test app for Sparkle to quit and reopen it.
    run("/usr/bin/open", "-g", "-n", app)
    until = time.monotonic() + 90
    result = work / "result.txt"
    while not result.exists() and time.monotonic() < until:
        time.sleep(0.2)
    if not result.exists() or result.read_text() != "PASS":
        raise RuntimeError(result.read_text() if result.exists() else
                           f"Timed out waiting for the installer. Started {[p.name for p in work.glob('pid-*')]}")
    before, after = [(work / f"pid-{build}").read_text() for build in (1, 2)]
    if (work / "update-click").read_text() != "Update":
        raise RuntimeError("Expected one explicit Update choice")
    updated = plistlib.loads(info.read_bytes())
    if before == after or updated["CFBundleVersion"] != "2" or updated["CFBundleIdentifier"] != identity:
        raise RuntimeError("Expected a new process running build 2 at the original path")
    run("codesign", "--verify", "--deep", "--strict", app)
    print("PASS One Update choice installed and relaunched build 2. Library, edited pixels, preferences and current-version check passed.")


def verify(work, archive=BUILD / "Lumado.zip", *, install=False):
    env = dict(os.environ, HOME=str(work), CFFIXED_USER_HOME=str(work), TMPDIR=str(work))

    def run(*cmd):
        subprocess.run(cmd, cwd=work, env=env, check=True, timeout=120)

    run("ditto", "-x", "-k", archive, "old")
    app = work / "old" / "Lumado.app"
    frameworks = app / "Contents" / "Frameworks"
    run("codesign", "--verify", "--deep", "--strict", app)
    # A framework file in the ZIP alone cannot prove the optional updater was compiled in.
    run(ROOT / "scripts/check-architecture.sh", app)
    imports = subprocess.check_output(
        ["nm", "-arch", "arm64", "-u", app / "Contents/MacOS/Lumado"], env=env, timeout=20
    )
    for symbol in (b"_OBJC_CLASS_$_SPUUpdater", b"_OBJC_CLASS_$_SPUStandardUserDriver"):
        if symbol not in imports.splitlines():
            raise RuntimeError("Missing Sparkle updater or user driver in arm64 executable")

    with (app / "Contents/Info.plist").open("rb") as plist:
        settings = plistlib.load(plist)
    if settings.get("CFBundleIdentifier") != "app.lumado.desktop" or settings.get("CFBundleExecutable") != "Lumado":
        raise RuntimeError("Expected the original Lumado application")
    for flag in ("SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction"):
        if settings.get(flag) is not True:
            raise RuntimeError(f"Packaged app needs {flag} enabled. Rebuild Lumado.zip.")
    if (not settings.get("SUFeedURL", "").startswith("https://")
            or len(base64.b64decode(settings.get("SUPublicEDKey", ""), validate=True)) != 32
            or settings.get("SUEnableAutomaticChecks") is not False):
        raise RuntimeError("Packaged app has incomplete update configuration")
    print("The Apple silicon executable includes the updater and the signed feed requirements are enabled.", flush=True)

    run(
        "xcrun", "swiftc", ROOT / "scripts/updater-test/Probe.swift",
        "-warnings-as-errors", "-F", frameworks, "-Xlinker", "-rpath", "-Xlinker", frameworks,
        "-o", "probe",
    )

    if install:
        run("xcrun", "swiftc", ROOT / "scripts/updater-test/Install.swift",
            ROOT / "Sources/Lumado/UpdateInstaller.swift",
            ROOT / "Sources/Lumado/Library.swift", ROOT / "Sources/Lumado/Artwork.swift",
            ROOT / "Sources/Lumado/FastPNG.swift",
            "-warnings-as-errors", "-F", frameworks, "-Xlinker", "-rpath",
            "-Xlinker", "@executable_path/../Frameworks", "-o", "InstallProbe")

    with HTTPServer(("127.0.0.1", 0), Feed) as server:
        server.root, server.requests = work, []
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            run("./probe", str(server.server_port), *(["--install"] if install else []))
            if install:
                rehearse_install(work, run)
        finally:
            server.shutdown()
            thread.join()
        expected = ["/appcast.xml"] * 3 + ["/Lumado.zip", "/appcast.xml"]
        if install:
            expected += ["/appcast.xml", "/Lumado.zip", "/appcast.xml"]
        if server.requests != expected:
            raise RuntimeError(f"Unexpected requests: {server.requests}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--install", action="store_true", help="also update a disposable test app via Sparkle")
    args = parser.parse_args()
    SCRATCH.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=SCRATCH) as directory:
        verify(Path(directory), install=args.install)
    print("PASS signed loopback update probe")
