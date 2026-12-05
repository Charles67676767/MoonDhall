"""Verify formatting and CBOR text round trips across the pinned success corpus."""
import json
from collections import Counter

from conformance import ROOT, MANIFEST, corpus, raw_engine


def batch(requests):
    results = []
    for start in range(0, len(requests), 32):
        results.extend(raw_engine(requests[start:start + 32]))
    assert len(results) == len(requests), "Incomplete bridge response"
    return results


def main():
    base = corpus()
    files = sorted(path for suite in MANIFEST["suites"]
                   for path in (base / suite / "success").rglob("*.dhall")
                   if path.name.endswith(("A.dhall", "B.dhall")))
    # This count is anchored to the revision in tests/upstream.json.
    assert len(files) == 2010, "Pinned success corpus changed or is incomplete"
    sources = [path.read_text(encoding="utf-8") for path in files]
    encoded = batch([{"op": "parse", "source": source} for source in sources])
    formatted = batch([{"op": "syntax", "source": source} for source in sources])
    decoded = batch([{"op": "decode", "source": value.get("result", "")}
                     for value in encoded])
    records = []
    for name, output in [("format", formatted), ("decode", decoded)]:
        reparsed = batch([{"op": "parse", "source": value.get("result", "")}
                          for value in output])
        for path, original, printed, actual in zip(files, encoded, output, reparsed):
            passed = ("result" in original and "result" in printed and
                      actual.get("result") == original["result"])
            records.append({"case": path.relative_to(base).as_posix(),
                            "operation": name, "status": "pass" if passed else "fail"})
    counts = dict(Counter(record["status"] for record in records))
    report = {"revision": MANIFEST["revision"], "source_cases": len(files),
              "counts": counts, "results": records}
    target = ROOT / ".local/roundtrip-report.json"
    target.parent.mkdir(exist_ok=True)
    target.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in report.items() if key != "results"}))
    failures = [record for record in records if record["status"] != "pass"]
    if failures:
        print(json.dumps(failures[:10]))
        raise SystemExit(1)


if __name__ == "__main__":
    main()
