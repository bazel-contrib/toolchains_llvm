"""Check that the real Darwin generator action uses the corrected source CLI."""

import json
from pathlib import Path
import sys


def validate(document, source_clis):
    expected = set(source_clis)
    if not expected:
        raise ValueError("No source-built Kido CLI in the configured dependencies")
    fragments = {str(f["id"]): f for f in document.get("pathFragments", [])}

    def artifact_path(artifact):
        if "execPath" in artifact:
            return artifact["execPath"]
        parts, seen = [], set()
        fragment = str(artifact["pathFragmentId"])
        while fragment != "0":
            if fragment in seen:
                raise ValueError("Cyclic action path fragments")
            seen.add(fragment)
            entry = fragments[fragment]
            parts.append(entry["label"])
            fragment = str(entry.get("parentId", 0))
        return "/".join(reversed(parts))

    artifacts = {str(a["id"]): artifact_path(a) for a in document.get("artifacts", [])}
    sets = {str(s["id"]): s for s in document.get("depSetOfFiles", [])}
    actions = [a for a in document.get("actions", []) if a.get("mnemonic") == "DarwinGenerate"]
    if not actions:
        raise ValueError("No Darwin generator action to verify")
    for action in actions:
        pending = list(action.get("inputDepSetIds", []))
        seen, inputs = set(), set()
        while pending:
            identifier = str(pending.pop())
            if identifier in seen:
                continue
            seen.add(identifier)
            group = sets[identifier]
            inputs.update(artifacts[str(i)] for i in group.get("directArtifactIds", []))
            pending.extend(group.get("transitiveDepSetIds", []))
        if not inputs.intersection(expected):
            raise ValueError("Darwin generator does not declare the source-built Kido CLI")
    return len(actions)


if __name__ == "__main__":
    document = json.loads(Path(sys.argv[1]).read_text())
    count = validate(document, Path(sys.argv[2]).read_text().splitlines())
    print(f"Verified source-built Kido in {count} Darwin generator actions")
