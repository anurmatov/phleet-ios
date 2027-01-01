"""Verify xcresult exports without Xcode and index the combined CI artifact."""
import json
import os
import shutil
import sys
import tempfile
from collections import Counter, defaultdict
from pathlib import Path

SHARDS = ("unit", "ui-conversation", "ui-control", "ui-other")
BUNDLES = ("PhleetTests", "PhleetUITests")
RESULTS = ("Passed", "Failed", "Skipped", "Expected Failure")
KEYS = ("totalTestCount", "passedTests", "failedTests", "skippedTests", "expectedFailures")
CAPTURES = {
    f"human-input-{prefix}{mode}-{stage}": f"{mode}-{stage}-{kind}"
    for mode in ("choice", "text", "preset")
    for stage in ("literal-request", "confirm")
    for prefix, kind in (("", "screenshot"), ("accessibility-", "accessibility"))
}


def cases(nodes, bundle=None):
    for node in nodes:
        kind = node["nodeType"]
        if kind.endswith("test bundle"):
            bundle = node["name"].removesuffix(".xctest")
        if kind == "Test Case":
            yield bundle, node["nodeIdentifier"], node["result"]
        yield from cases(node.get("children") or [], bundle)


def totals(counts):
    return [sum(counts.values())] + [counts[result] for result in RESULTS]


def table(title, rows):
    return ["", f"| {title} | cases | passed | failed | skipped | expected failure |",
            "|---|---|---|---|---|---|"] + [
        f"| {name} | " + " | ".join(map(str, totals(counts))) + " |"
        for name, counts in rows.items()
    ]


def aggregate(out):
    problems = []
    seen = set()
    combined = {name: Counter() for name in BUNDLES}
    shards = {name: Counter() for name in SHARDS}
    captures = defaultdict(list)
    for shard, counts in shards.items():
        folder = out / "shards" / f"Phleet-shard-evidence-{shard}"
        expected = "PhleetTests" if shard == "unit" else "PhleetUITests"
        try:
            tree = json.loads((folder / "tests.json").read_text())
            summary = json.loads((folder / "summary.json").read_text())
            for bundle, identifier, result in cases(tree["testNodes"]):
                if bundle != expected or not identifier or result not in RESULTS:
                    raise ValueError(f"unexpected test: {bundle}/{identifier}: {result}")
                if (bundle, identifier) in seen:
                    problems.append(f"{shard}: duplicate {bundle}/{identifier}")
                seen.add((bundle, identifier))
                counts[result] += 1
            combined[expected].update(counts)
            if not counts or [summary[k] for k in KEYS] != totals(counts):
                problems.append(f"{shard}: empty tree or summary disagrees with tree")

            attachments = folder / "attachments"
            manifest = attachments / "manifest.json"
            if manifest.exists():
                for block in json.loads(manifest.read_text()):
                    for item in block.get("attachments", []):
                        label = item.get("suggestedHumanReadableName") or ""
                        for name in CAPTURES:
                            if Path(label).stem == name or label.startswith(name + "_"):
                                source = attachments / Path(item["exportedFileName"]).name
                                captures[name].append((source, block.get("testIdentifier", "")))
        except (OSError, KeyError, TypeError, ValueError) as error:
            problems.append(f"{shard}: {error}")

    env = os.environ
    lines = [f"head: {env.get('HEAD_SHA')} (checked out {env.get('GITHUB_SHA')})",
             f"run: {env.get('GITHUB_SERVER_URL')}/{env.get('GITHUB_REPOSITORY')}/actions/runs/{env.get('GITHUB_RUN_ID')}",
             f"shards: {env.get('TEST_OUTCOME')}"]
    lines += table("shard", shards) + table("combined bundle", combined)
    lines += ["", "| capture | file | bytes | test |", "|---|---|---|---|"]
    (out / "human-input").mkdir(exist_ok=True)
    for name, stem in CAPTURES.items():
        matches = captures[name]
        if len(matches) != 1 or not matches[0][0].is_file() or not matches[0][0].stat().st_size:
            problems.append(f"{name}: expected one non-empty file")
            continue
        source, test = matches[0]
        target = out / "human-input" / (stem + source.suffix)
        shutil.copyfile(source, target)
        lines.append(f"| {name} | human-input/{target.name} | {target.stat().st_size} | {test} |")

    lines += ["", "Raw exports and attachments: shards/. Original bundles: Phleet-xcresult-*.",
              "", "export problems:"]
    lines += [f"- {problem}" for problem in problems] or ["- none"]
    (out / "INDEX.md").write_text("\n".join(lines) + "\n")
    return problems


def self_test(out):
    def write(shard, name, value):
        path = out / "shards" / f"Phleet-shard-evidence-{shard}" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(value))
        return path

    def tree(bundle, identifier):
        case = dict(nodeType="Test Case", nodeIdentifier=identifier, result="Passed")
        return dict(testNodes=[dict(nodeType="Unit test bundle", name=bundle, children=[case])])

    for shard in SHARDS:
        write(shard, "tests.json", tree(BUNDLES[0 if shard == "unit" else 1], shard))
        write(shard, "summary.json", dict(zip(KEYS, [1, 1, 0, 0, 0])))
    items = []
    for name in CAPTURES:
        items.append(dict(suggestedHumanReadableName=name + "_0.png", exportedFileName=name))
        capture = write("ui-control", "attachments/" + name, "pixels")
    write("ui-control", "attachments/manifest.json", [dict(attachments=items)])
    assert not aggregate(out)
    assert len(list((out / "human-input").iterdir())) == 12
    assert "| PhleetUITests | 3 | 3 |" in (out / "INDEX.md").read_text()
    capture.write_bytes(b"")
    write("ui-other", "tests.json", tree("PhleetUITests", "ui-control"))
    write("unit", "summary.json", dict.fromkeys(KEYS, 0))
    write("ui-conversation", "tests.json", tree("Unknown", "extra"))
    errors = "\n".join(aggregate(out))
    for reason in ("non-empty", "duplicate", "disagrees", "unexpected test"):
        assert reason in errors, errors
    print("aggregate-portable-evidence: self-test passed")


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        with tempfile.TemporaryDirectory() as directory:
            self_test(Path(directory))
    else:
        output = Path("build/portable-evidence")
        errors = aggregate(output)
        print((output / "INDEX.md").read_text())
        sys.exit(bool(errors))
