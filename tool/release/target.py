"""Resolve an official release to one commit, then publish only its expected files."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def resolve(tag):
    match = re.fullmatch(r"ark_novel-v(\d+\.\d+\.\d+)", tag, re.ASCII)
    require(match, "版本标签格式错误")
    version = match[1]
    commit = run("git", "rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}")
    require(commit in run("git", "rev-list", "--first-parent", "HEAD").splitlines(), "标签不在 main 的主线上")
    pubspec = run("git", "show", f"{commit}:pubspec.yaml")
    require(re.findall(r"^version: (\S+)\+\d+$", pubspec, re.M) == [version], "标签与应用版本不符")
    manifest = json.loads(run("git", "show", f"{commit}:.release-please-manifest.json"))
    require(manifest["."] == version, "标签与发版清单不符")
    return commit, version


def digest(path):
    hashed = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            hashed.update(chunk)
    return hashed.hexdigest()


def packages(folder, version):
    paths = [folder / f"ArkNovel-{version}-{suffix}" for suffix in (
        "android-arm64.apk", "macos-arm64.dmg", "windows-x64.zip")]
    lines = []
    for path in paths:
        require(path.is_file() and not path.is_symlink() and path.stat().st_size, f"缺少有效安装包 {path.name}")
        lines.append(f"{digest(path)}  {path.name}\n")
    checksum = folder / "SHA256SUMS"
    with checksum.open("x", encoding="ascii") as stream:
        stream.writelines(lines)
    return paths + [checksum]


def publish(tag, paths, assets):
    # 中途断线后可以重跑 publish。仅跳过服务器已完整接收的同一份文件，绝不替换其他构建。
    existing = {asset["name"]: asset for asset in assets}
    missing = []
    for path in paths:
        asset = existing.get(path.name)
        if asset is None:
            missing.append(path)
            continue
        require(asset["state"] == "uploaded" and asset.get("digest") == f"sha256:{digest(path)}",
                f"{path.name} 已存在，内容不匹配或无法校验，拒绝覆盖")
    # 逐一上传，SHA256SUMS 最后到达，作为整套文件已就绪的标志。
    for path in missing:
        subprocess.run(["gh", "release", "upload", tag, path], check=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("tag")
    parser.add_argument("--publish", metavar="EXPECTED_COMMIT")
    args = parser.parse_args()
    commit, version = resolve(args.tag)
    info = json.loads(run("gh", "api", "repos/{owner}/{repo}/releases/tags/" + args.tag))
    require(info["tag_name"] == args.tag and not info["draft"] and not info["prerelease"], "需要已公开的正式 Release")
    require(not info.get("immutable"), "该 Release 已锁定，无法追加安装包")
    if not args.publish:
        print(f"commit={commit}\nversion={version}")
        return

    require(commit == args.publish, "构建期间版本标签发生变化")
    paths = packages(Path("build/packages"), version)
    publish(args.tag, paths, info["assets"])


if __name__ == "__main__":
    main()
