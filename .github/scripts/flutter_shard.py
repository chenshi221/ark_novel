"""Run one disjoint group of Flutter test files on a CI runner."""

import os
import sys
from pathlib import Path


def select_shard(root, index, count):
    if not 1 <= index <= count:
        raise ValueError("分片序号必须在 1 到分片总数之间")
    files = [(path.stat().st_size, path) for path in root.rglob("*_test.dart") if path.is_file()]
    if len(files) < count:
        raise ValueError("测试文件数小于分片数")
    # 按文件分组避免每台机器都加载全套测试。优先分配大文件，同样大小按路径排序。
    groups = [[] for _ in range(count)]
    sizes = [0] * count
    for size, path in sorted(files, key=lambda item: (-item[0], item[1])):
        group = min(range(count), key=lambda i: (sizes[i], len(groups[i])))
        groups[group].append(path)
        sizes[group] += size
    return groups[index - 1]


if __name__ == "__main__":
    index, count = map(int, sys.argv[1:])
    files = select_shard(Path("test"), index, count)
    print(f"Flutter 测试分片 {index}/{count}，共 {len(files)} 个文件", flush=True)
    os.execvp("flutter", ["flutter", "test", "--no-pub", *map(str, files)])
