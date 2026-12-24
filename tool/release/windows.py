"""Ship the complete Flutter runner directory, excluding debug and linker outputs."""
from pathlib import Path
import sys
import zipfile


def package(root, output):
    for name in ("ark_novel.exe", "flutter_windows.dll", "data/app.so", "data/icudtl.dat", "data/flutter_assets/AssetManifest.bin"):
        if not (root / name).is_file():
            raise SystemExit(f"Windows 构建不完整，缺少 {name}")
    output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(output, "x", compression=zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(root.rglob("*")):
            if path.is_file() and path.suffix.lower() not in {".pdb", ".lib", ".exp", ".ilk", ".symbols"}:
                archive.write(path, path.relative_to(root))
        archive.write("LICENSE", "LICENSE.txt")


if __name__ == "__main__":
    package(Path("build/windows/x64/runner/Release"), Path(f"build/packages/ArkNovel-{sys.argv[1]}-windows-x64.zip"))
