"""Stage the signed Sparkle ZIP and appcast for a Mac release. Never publishes."""
import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / ".build/vendor/bin"
ACCOUNT = "app.lumado.desktop"
RELEASES = "https://github.com/GregStarling/lumado/releases"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def check_feed(directory, info, prefix):
    xml = directory / "appcast.xml"
    channel = ET.parse(xml).find("channel")
    version = info["CFBundleShortVersionString"]
    archive = directory / f"Lumado-{version}.zip"
    if (channel is None or channel.findtext(SPARKLE + "bundleIdentifier") != ACCOUNT
            or len(channel.findall("item")) != 1):
        raise ValueError("Expected one Lumado update")
    item = channel.find("item")
    enclosure = item.find("enclosure")
    if (item.findtext(SPARKLE + "version") != info["CFBundleVersion"]
            or item.findtext(SPARKLE + "shortVersionString") != version
            or item.findtext(SPARKLE + "minimumSystemVersion") != info["LSMinimumSystemVersion"]
            or enclosure is None or enclosure.get("url") != prefix + archive.name
            or enclosure.get("length") != str(archive.stat().st_size)
            or not enclosure.get(SPARKLE + "edSignature")):
        raise ValueError("Appcast does not match the release")
    return enclosure.get(SPARKLE + "edSignature")


def stage(root):
    app = root / "Lumado.app"
    destination = root / "updates"
    if destination.exists():
        raise FileExistsError(destination)
    plist = (app / "Contents/Info.plist").read_bytes()
    if plist != (ROOT / "Resources/Info.plist").read_bytes():
        raise ValueError("Use the release checkout matching this app")
    info = plistlib.loads(plist)
    version = info["CFBundleShortVersionString"]
    if (info["CFBundleIdentifier"] != ACCOUNT
            or info["SUFeedURL"] != RELEASES + "/latest/download/appcast.xml"
            or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version)
            or tuple(map(int, version.split("."))) <= (1, 0, 2) or int(info["CFBundleVersion"]) <= 16):
        raise ValueError("Expected a new Lumado release after 1.0.2 (16)")
    requirement = ('anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists '
                   'and certificate leaf[subject.OU] = "K65BH72P5Y" and identifier "app.lumado.desktop"')
    subprocess.run(["codesign", "--verify", "--strict", "--deep", "--all-architectures",
                    "-R", "=" + requirement, app], check=True)
    subprocess.run(["xcrun", "stapler", "validate", app], check=True)
    public = subprocess.check_output([TOOLS / "generate_keys", "--account", ACCOUNT, "-p"], text=True)
    if public.strip() != info["SUPublicEDKey"]:
        raise ValueError("This Mac's Lumado signing key does not match the app")

    # The ZIP submitted to Apple predates stapling. Archive the stapled app anew.
    with tempfile.TemporaryDirectory(dir=root) as temp:
        output = Path(temp) / "updates"
        output.mkdir()
        archive = output / f"Lumado-{version}.zip"
        prefix = f"{RELEASES}/download/v{version}/"
        subprocess.run(["ditto", "-c", "-k", "--keepParent", app, archive], check=True)
        subprocess.run([TOOLS / "generate_appcast", "--account", ACCOUNT, "--maximum-deltas", "0",
                        "--download-url-prefix", prefix, output], check=True)
        signature = check_feed(output, info, prefix)
        verify = [TOOLS / "sign_update", "--account", ACCOUNT, "--verify"]
        subprocess.run([*verify, output / "appcast.xml"], check=True)
        subprocess.run([*verify, archive, signature], check=True)
        output.rename(destination)
    print(f"Verified {destination}/appcast.xml and {archive.name} for v{version}. Nothing uploaded.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Staging directory with the stapled Lumado.app")
    stage(parser.parse_args().directory.resolve(strict=True))
