import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from flutter_shard import select_shard


class FlutterShardTest(unittest.TestCase):
    def test_complete_stable_partition(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "nested").mkdir()
            (root / "helper.dart").touch()
            paths = [root / name for name in ("z_test.dart", "nested/a b_test.dart", "a_test.dart", "b_test.dart", "c_test.dart")]
            for path, size in zip(paths, [9, 4, 4, 3, 2]):
                path.write_bytes(b"x" * size)
            groups = [select_shard(root, i, 3) for i in (1, 2, 3)]
            self.assertCountEqual([path for group in groups for path in group], paths)
            self.assertEqual(groups, [[paths[0]], [paths[2], paths[3]], [paths[1], paths[4]]])

    def test_preserve_arguments_and_exit_code(self):
        script = Path(__file__).resolve().with_name("flutter_shard.py")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test").mkdir()
            (root / "test/a b_test.dart").touch()
            flutter = root / "flutter"
            flutter.write_text('#!/bin/sh\nfor arg do echo "$arg"; done\nexit 42\n')
            flutter.chmod(0o755)
            result = subprocess.run(
                [sys.executable, script, "1", "1"], cwd=root, env={**os.environ, "PATH": directory}, text=True, capture_output=True
            )
            self.assertEqual(result.returncode, 42, result.stderr)
            self.assertEqual(result.stdout.splitlines()[-3:], ["test", "--no-pub", "test/a b_test.dart"])

    def test_reject_invalid_and_empty_shards(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "one_test.dart").touch()
            for index, count in [(0, 1), (2, 1), (1, 0), (1, 2)]:
                with self.subTest(index=index, count=count), self.assertRaises(ValueError):
                    select_shard(root, index, count)
