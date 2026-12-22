import hashlib
import json
import re
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.request import urlopen


REPOSITORY = "https://github.com/zigtools/zls"
ZIG_INDEX = "https://ziglang.org/download/index.json"
VERSION = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"


def version_key(version):
    return tuple(map(int, version.split(".")))


def release_commit(tag):
    ref = f"refs/tags/{tag}"
    output = subprocess.check_output(
        ["git", "ls-remote", "--exit-code", REPOSITORY, ref, f"{ref}^{{}}"], text=True
    )
    refs = {name: sha for sha, name in map(str.split, output.splitlines())}
    commit = refs.get(f"{ref}^{{}}") or refs[ref]
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError(f"Invalid commit for ZLS tag {tag}")
    return commit


def install_zig(download, directory):
    directory.mkdir()
    archive = directory / "zig.tar.xz"
    with urlopen(download["tarball"], timeout=60) as response, archive.open("wb") as file:
        shutil.copyfileobj(response, file)
    with archive.open("rb") as file:
        if hashlib.file_digest(file, "sha256").hexdigest() != download["shasum"]:
            raise ValueError(f"Checksum mismatch for {download['tarball']}")
    with tarfile.open(archive) as tar:
        tar.extractall(directory, filter="data")
    return next(directory.glob("*/zig"))


def main(release_pages):
    build = Path("build.zig")
    manifest = Path("build.zig.zon")
    build_text = build.read_text()
    manifest_text = manifest.read_text()
    releases_start = "const supported_zls_releases = [_][]const u8{\n"
    before_releases, _, releases = build_text.partition(releases_start)
    release_list, _, after_releases = releases.partition("};\n")
    supported = set(re.findall(rf'^    "({VERSION})",$', release_list, re.MULTILINE))
    pinned = set(re.findall(rf'\.@"zls_({VERSION})"\s*=', manifest_text))
    if not supported or supported != pinned:
        raise ValueError("The ZLS release list and manifest pins must match")

    minimum = version_key(re.search(rf'\.minimum_zig_version = "({VERSION})"', manifest_text)[1])
    candidates = {}
    for page in release_pages:
        for release in page:
            tag = release["tag_name"]
            version = tag.removeprefix("v")
            if release["draft"] or release["prerelease"] or not re.fullmatch(VERSION, version):
                continue
            if version not in supported and version_key(version) >= minimum:
                candidates.setdefault(version, tag)
    if not candidates:
        print("No new stable ZLS releases to bundle.")
        return

    with urlopen(ZIG_INDEX, timeout=30) as response:
        zig_index = json.load(response)
    compilers = sorted(
        (v for v in zig_index if re.fullmatch(VERSION, v) and "x86_64-linux" in zig_index[v]),
        key=version_key,
        reverse=True,
    )
    dependencies_start = "    .dependencies = .{\n"
    before_dependencies, _, dependencies = manifest_text.partition(dependencies_start)
    dependency_list, end, after_dependencies = dependencies.partition("\n    },\n")
    if not end:
        raise ValueError("Could not find the manifest dependencies block")

    with TemporaryDirectory(prefix="zls-update-") as temp:
        installed = {}
        for version, tag in sorted(candidates.items(), key=lambda item: version_key(item[0])):
            # Prefer the exact compiler used by automatic selection. A ZLS patch
            # can also be explicitly selected with another Zig patch in its series.
            series = version_key(version)[:2]
            compatible = next(
                (v for v in compilers if version_key(v) >= minimum and version_key(v)[:2] == series),
                None,
            )
            compiler = version if version in compilers else compatible
            if compiler is None:
                print(f"Waiting for a stable Zig compiler for ZLS {version}.", flush=True)
                continue
            print(f"Testing ZLS {version} with Zig {compiler}.", flush=True)
            if compiler not in installed:
                installed[compiler] = install_zig(zig_index[compiler]["x86_64-linux"], Path(temp) / compiler)
            zig = installed[compiler]
            url = f"git+{REPOSITORY}#{release_commit(tag)}"
            package_hash = subprocess.check_output([zig, "fetch", url], text=True).strip()
            if not re.fullmatch(rf"zls-{re.escape(version)}-[A-Za-z0-9_-]+", package_hash):
                raise ValueError(f"Unexpected package hash for ZLS {version}: {package_hash}")

            release_list += f'    "{version}",\n'
            dependency_list += (
                f'\n        .@"zls_{version}" = .{{\n'
                f'            .url = "{url}",\n'
                f'            .hash = "{package_hash}",\n'
                "            .lazy = true,\n"
                "        },"
            )
            build.write_text(before_releases + releases_start + release_list + "};\n" + after_releases)
            manifest.write_text(before_dependencies + dependencies_start + dependency_list + end + after_dependencies)
            subprocess.run([zig, "fmt", "--check", build, manifest], check=True)
            subprocess.run([zig, "build", "test", f"-Dzls_version={version}", "--summary", "all"], check=True)


if __name__ == "__main__":
    main(json.load(sys.stdin))
