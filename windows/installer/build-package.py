"""Publish the self-contained Windows app and compile its NSIS installer."""

import argparse
import json
import os
import re
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path


INSTALLER = Path(__file__).resolve().parent / "ServerMonitor.nsi"
ROOT = INSTALLER.parents[2]
PROJECT = ROOT / "windows/ServerMonitor.Windows/ServerMonitor.Windows.csproj"
NOTICE_NAMES = {
    "license", "license.md", "license.txt", "notice", "notice.txt",
    "third-party-notices.txt", "thirdpartynotices.txt",
}


def project_version():
    output = subprocess.check_output(
        ["dotnet", "msbuild", str(PROJECT), "-nologo", "-getProperty:Version"],
        cwd=ROOT,
        text=True,
    )
    version = output.strip().splitlines()[-1]
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise SystemExit(f"Expected a three-part ServerMonitor version, got {version!r}")
    return version


def resolved_packages(assets):
    packages = {key for key, item in assets["libraries"].items() if item["type"] == "package"}
    for framework in assets["project"]["frameworks"].values():
        for item in framework.get("downloadDependencies", []):
            version = item["version"].strip("[]").split(",", 1)[0].strip()
            packages.add(f"{item['name']}/{version}")
    return packages


def write_package_notices(output):
    assets_path = PROJECT.parent / "obj/project.assets.json"
    assets = json.loads(assets_path.read_text(encoding="utf-8-sig"))
    runtime_notice = False
    notices = ["Third-party license notices for ServerMonitor for Windows"]
    seen_texts = set()
    for package in sorted(resolved_packages(assets), key=str.lower):
        for folder in assets["packageFolders"]:
            directory = Path(folder) / package.lower()
            if directory.is_dir():
                break
        else:
            continue

        files = {entry for entry in directory.iterdir() if entry.name.lower() in NOTICE_NAMES and entry.is_file()}
        if package.split("/", 1)[0].lower() == "ssh.net":
            files.add(INSTALLER.parent / "SSH.NET-LICENSE.txt")

        nuspec = next(directory.glob("*.nuspec"), None)
        if nuspec:
            license_entry = ET.parse(nuspec).find(".//{*}license")
            if license_entry is not None and license_entry.text:
                if license_entry.get("type") == "file":
                    license_file = (directory / license_entry.text).resolve()
                    if license_file.is_relative_to(directory.resolve()) and license_file.is_file():
                        files.add(license_file)
                elif not files:
                    notices.append(f"{package}\nLicense declared by package: {license_entry.text}")

        if package.lower().startswith("microsoft.netcore.app.runtime.win-x64/") and files:
            runtime_notice = True
        for path in sorted(files):
            contents = path.read_text(encoding="utf-8-sig", errors="replace").strip()
            if contents and contents not in seen_texts:
                notices.append(f"{package} ({path.name})\n{contents}")
                seen_texts.add(contents)

    if not runtime_notice:
        raise SystemExit("The restored .NET Windows runtime did not provide license notices")
    output.write_text("\n\n".join(notices) + "\n", encoding="utf-8")


def package(output, compiler):
    version = project_version()
    output.mkdir(parents=True, exist_ok=True)
    target = output / f"ServerMonitor-v{version}-Windows-x64-Setup.exe"
    switches = "/" if os.name == "nt" else "-"

    with tempfile.TemporaryDirectory(prefix="servermonitor-package-") as scratch:
        publish = Path(scratch) / "publish"
        subprocess.run(
            [
                "dotnet", "publish", str(PROJECT), "-c", "Release",
                "-r", "win-x64", "--self-contained", "true", "-o", str(publish),
                "-p:PublishSingleFile=true", "-p:IncludeAllContentForSelfExtract=true",
                "-p:DebugType=None", "-p:DebugSymbols=false",
            ],
            cwd=ROOT,
            check=True,
        )
        executable = publish / "ServerMonitor.exe"
        if not executable.is_file() or any(path != executable for path in publish.iterdir()):
            raise SystemExit("Expected the Windows publish output to contain only ServerMonitor.exe")

        shutil.copyfile(ROOT / "LICENSE", publish / "LICENSE.txt")
        write_package_notices(publish / "THIRD-PARTY-NOTICES.txt")
        command = [
            compiler, f"{switches}DVERSION={version}", f"{switches}DPUBLISH_DIR={publish}",
            f"{switches}DINSTALLER_PATH={target}",
        ]
        icon = PROJECT.parent / "Assets/ServerMonitor.ico"
        if icon.is_file():
            command.append(f"{switches}DICON_FILE={icon}")
        subprocess.run([*command, str(INSTALLER)], cwd=ROOT, check=True)

    if not target.is_file() or target.stat().st_size == 0:
        raise SystemExit(f"The installer was not created at {target}")
    print(target)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--makensis", default=shutil.which("makensis"))
    options = parser.parse_args()
    if not options.makensis:
        parser.error("NSIS is required; add makensis to PATH or use --makensis")
    package(options.output_dir.resolve(), str(Path(options.makensis).resolve()))
