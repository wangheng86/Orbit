"""One million empty files in a disposable test directory, never a user directory."""

import pathlib, subprocess, tempfile, statistics, os

root = pathlib.Path(__file__).resolve().parents[2]
os.environ["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
with tempfile.TemporaryDirectory(dir="/private/tmp") as tmp:
    work = pathlib.Path(tmp)
    for ver in ["v1.0.0", "candidate"]:
        out = work / ver
        out.mkdir()
        for file in ["Tree.swift", "Scanner.swift", "Bulk.cpp", "Bulk.h", "Recent.hpp"]:
            path = "Sources/" + file
            (out / file).write_bytes(
                (root / path).read_bytes()
                if ver == "candidate"
                else subprocess.check_output(
                    ["git", "show", ver + ":" + path], cwd=root
                )
            )
        subprocess.run(
            ["xcrun", "clang++", "-std=c++20", "-O3", "-c", "Bulk.cpp", "-o", "Bulk.o"],
            cwd=out,
            check=True,
        )
        subprocess.run(
            [
                "xcrun",
                "swiftc",
                "-O",
                "-import-objc-header",
                "Bulk.h",
                "Tree.swift",
                "Scanner.swift",
                root / "Tests/Beta/Performance.swift",
                "Bulk.o",
                "-lc++",
                "-o",
                "scan",
            ],
            cwd=out,
            check=True,
        )
    fixture = work / "tree"
    fixture.mkdir()
    for i in range(1000):
        folder = fixture / str(i)
        folder.mkdir()
        for j in range(1000):
            os.close(
                os.open(folder / str(j), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            )
        if i % 200 == 0:
            print("created", i * 1000, flush=True)

    def run(v, n):
        data = subprocess.check_output([work / v / "scan", fixture, str(n)], text=True)
        print(v, data.strip(), flush=True)
        return list(map(float, data.splitlines()[-1].split()))

    results = {"v1.0.0": [], "candidate": []}
    for ver in results:
        run(ver, 1)
    for i in range(5):
        for ver in list(results)[:: (-1 if i % 2 else 1)]:
            results[ver].append(run(ver, 1))
    for ver, rows in results.items():
        print("median", ver, [statistics.median(s) for s in zip(*rows)], flush=True)
    run("candidate", 10)
