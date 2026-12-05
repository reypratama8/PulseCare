#!/usr/bin/env python3
"""Reproduce a bounded, disposable duplicate fixture. Python 3.9+; no dependencies."""
import argparse
import json
import pathlib
import random
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument("--binary", type=pathlib.Path, default=pathlib.Path(__file__).resolve().parents[1] / "dist/pulsectl")
args = parser.parse_args()
binary = args.binary.resolve()
results = []
with tempfile.TemporaryDirectory(prefix="pulsecare-benchmark-") as temporary:
    root = pathlib.Path(temporary).resolve()
    rng = random.Random(42)
    for i in range(5000):
        folder = root / f"{i // 100:02}"
        folder.mkdir(exist_ok=True)
        (folder / f"{i:05}.bin").write_bytes(rng.randbytes(4096))
    copies = root / "copies"
    copies.mkdir()
    for i in range(1000):
        (copies / f"{i:05}.bin").write_bytes((root / f"{i // 100:02}/{i:05}.bin").read_bytes())
    expected = {str(copies / f"{i:05}.bin") for i in range(1000)}
    for index in range(1, 4):
        value = json.loads(subprocess.check_output([str(binary), "benchmark", "--root", str(root)], timeout=150))
        report = value["report"]
        actual = {finding["snapshot"]["path"] for finding in report["findings"]}
        assert actual == expected, "Duplicate precision/recall differs from the known fixture"
        assert not report["partial"] and report["skipped"] == 0, "Incomplete benchmark coverage"
        results.append({"run": index, "wallSeconds": value["wallSeconds"], "cpuSeconds": value["after"]["cpuSeconds"] - value["before"]["cpuSeconds"], "peakResidentBytes": value["after"]["peakResidentBytes"], "endingPhysicalFootprintBytes": value["after"]["physicalFootprintBytes"], "examinedEntries": report["examined"], "expectedDuplicateFiles": 1000, "foundDuplicateFiles": len(actual), "falsePositives": 0, "falseNegatives": 0, "partial": False, "skipped": 0})
print(json.dumps({"fixture": {"seed": 42, "files": 6000, "fileSize": 4096, "totalLogicalBytes": 24576000, "expectedDuplicates": 1000}, "runs": results}, indent=2))
