"""Inspect local Android artifacts with Build Tools. Never install, launch or sign them."""
import argparse
from dataclasses import dataclass
import os
from pathlib import Path
import re
import subprocess
from zipfile import BadZipFile, ZipFile


APP = "com.inkpage.reader"
MIN_API = 24
TARGET_API = 37


@dataclass(frozen=True)
class Package:
    code: int
    signers: frozenset[str]


def validate(info: str, certificates: str, files: set[str], *, previous=False) -> Package:
    header = next((line for line in info.splitlines() if line.startswith("package: ")), "")
    fields = dict(re.findall(r"(\w+)='([^']*)'", header))
    if fields.get("name") != APP or "split" in fields or re.search(r"^uses-split:", info, re.M):
        raise ValueError("expected a standalone " + APP + " APK")
    if not fields.get("versionCode", "").isdecimal() or not fields.get("versionName"):
        raise ValueError("missing version")
    # Build Tools 37 includes scheme and API range. The source stamp is not an app signer.
    signers = frozenset(digest.lower() for digest in re.findall(
        r"^(?:Signer #\d+|V\d+(?:\.\d+)? Signer(?: #\d+)?:"
        r"(?: \(minSdkVersion=\d+, maxSdkVersion=\d+\))?)"
        r" certificate SHA-256 digest: ([0-9a-fA-F]{64})$", certificates, re.MULTILINE))
    if not signers:
        raise ValueError("missing signing certificate")
    package = Package(int(fields["versionCode"]), signers)
    if previous:
        return package
    sdk = dict(re.findall(r"^(\w*[sS]dkVersion):\s*'([^']*)'", info, re.M))
    minimum = int(sdk.get("minSdkVersion", sdk.get("sdkVersion", "0")))
    if not 0 < minimum <= MIN_API or int(sdk.get("targetSdkVersion", "0")) < TARGET_API:
        raise ValueError("missing or incompatible SDK levels")
    if int(sdk.get("maxSdkVersion", TARGET_API)) < TARGET_API:
        raise ValueError("maximum SDK does not include the target")
    launchers = set(re.findall(r"^launchable-activity: name='([^']+)'", info, re.M))
    if APP + ".MainActivity" not in launchers or "application-debuggable" in info.splitlines():
        raise ValueError("expected a release APK with a launcher")
    required = {"classes.dex", "lib/arm64-v8a/libapp.so", "lib/arm64-v8a/libflutter.so",
                "assets/flutter_assets/AssetManifest.bin"}
    if missing := required - files:
        raise ValueError("missing app files: " + ", ".join(sorted(missing)))
    return package


def check_update(candidate: Package, old: Package):
    if candidate.signers != old.signers:
        raise ValueError("different signing certificates")
    if candidate.code < old.code:
        raise ValueError("version downgrade")


def inspect(path: Path, *, previous=False) -> Package:
    path = path.resolve(strict=True)
    if not path.is_file():
        raise ValueError("expected a local file")
    root = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or Path.home() / "Android/Sdk"
    versions = [d for d in (Path(root) / "build-tools").glob("*")
                if re.fullmatch(r"\d+\.\d+\.\d+", d.name)
                and all((d / tool).is_file() for tool in ("aapt2", "apksigner"))]
    if not versions:
        raise ValueError("set ANDROID_HOME to an SDK with Android Build Tools")
    tools = max(versions, key=lambda d: tuple(map(int, d.name.split("."))))

    def run(tool, *args):
        return subprocess.check_output([tools / tool, *args, path], text=True, timeout=60)

    certificates = run("apksigner", "verify", "--print-certs")
    with ZipFile(path) as archive:
        files = {entry.filename for entry in archive.infolist() if entry.file_size > 0}
    return validate(run("aapt2", "dump", "badging"), certificates, files, previous=previous)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apk", type=Path, required=True)
    parser.add_argument("--previous", type=Path, action="append", default=[])
    args = parser.parse_args()
    try:
        candidate = inspect(args.apk)
        print(f"{APP} versionCode {candidate.code}: signature and package checks passed")
        for path in args.previous:
            previous = inspect(path, previous=True)
            check_update(candidate, previous)
            print(f"{previous.code} -> {candidate.code}: same signer set, no downgrade")
    except (BadZipFile, OSError, ValueError, subprocess.SubprocessError) as error:
        parser.exit(1, f"APK preflight failed: {error}\n")


if __name__ == "__main__":
    main()
