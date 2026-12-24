import hashlib
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
import zipfile

import target
import windows


class ReleaseTests(unittest.TestCase):
    def test_tag(self):
        with patch.object(target, "run", side_effect=["abc", "def\nabc", "version: 1.13.0+57", '{".": "1.13.0"}']):
            self.assertEqual(target.resolve("ark_novel-v1.13.0"), ("abc", "1.13.0"))

    def test_reject_wrong_tag_or_source(self):
        for tag in ("main", "v1.13.0", "ark_novel-v1.2.3-rc.1", "ark_novel-v1.2.3\n", "ark_novel-v1.2.3^{tree}"):
            with self.assertRaises(SystemExit):
                target.resolve(tag)
        for answers in (["abc", "def"], ["abc", "abc", "version: 1.2.4+1"],
                        ["abc", "abc", "version: 1.2.3+1", '{".": "1.2.4"}']):
            with patch.object(target, "run", side_effect=answers), self.assertRaises(SystemExit):
                target.resolve("ark_novel-v1.2.3")

    def test_three_files_and_checksums(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            names = ["ArkNovel-1.2.3-" + suffix for suffix in ("android-arm64.apk", "macos-arm64.dmg", "windows-x64.zip")]
            for name in names:
                with self.assertRaises(SystemExit):
                    target.packages(root, "1.2.3")
                (root / name).write_bytes(name.encode())
            (root / "extra.pdb").touch()
            files = target.packages(root, "1.2.3")
            self.assertEqual([p.name for p in files], names + ["SHA256SUMS"])
            self.assertEqual(files[-1].read_text().splitlines(), [f"{hashlib.sha256(n.encode()).hexdigest()}  {n}" for n in names])

    def test_resume_upload_without_overwriting_or_publishing_checksums_early(self):
        with TemporaryDirectory() as directory, patch.object(target.subprocess, "run") as upload:
            files = [Path(directory) / name for name in ("first.apk", "second.dmg", "third.zip", "SHA256SUMS")]
            for path in files:
                path.write_text(path.name)
            existing = [{"name": path.name, "state": "uploaded", "digest": "sha256:" + target.digest(path)} for path in files]
            for asset in [dict(existing[1], state="starter"), dict(existing[1], digest=None), dict(existing[1], digest="sha256:other")]:
                with self.assertRaises(SystemExit):
                    target.publish("tag", files, [asset])
                upload.assert_not_called()
            target.publish("tag", files, existing)
            upload.assert_not_called()
            target.publish("tag", files, existing[:1])
            self.assertEqual([c.args[0] for c in upload.call_args_list], [["gh", "release", "upload", "tag", p] for p in files[1:]])

    def test_windows_runtime(self):
        with TemporaryDirectory() as directory:
            root = Path(directory) / "Release"
            output = root.parent / "app.zip"
            with self.assertRaises(SystemExit):
                windows.package(root, output)
            files = ["ark_novel.exe", "flutter_windows.dll", "plugin.dll", "data/app.so", "data/icudtl.dat", "data/flutter_assets/AssetManifest.bin"]
            for name in files + ["symbols.pdb", "runner.lib"]:
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).touch()
            windows.package(root, output)
            with zipfile.ZipFile(output) as archive:
                self.assertCountEqual(archive.namelist(), files + ["LICENSE.txt"])
                self.assertIsNone(archive.testzip())


if __name__ == "__main__":
    unittest.main()
