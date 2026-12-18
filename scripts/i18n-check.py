#!/usr/bin/env python3
"""Check that the Korean edition (ko/) matches the English edition structurally.

Prose cannot be compared mechanically, but drift almost always shows in structure: a section, table row, code
block, command, path, or link added on one side only. For each English document this compares, with its ko/ twin:
  - heading levels, in order
  - number of table rows and of list items
  - number of fenced code blocks, and the lines of bash/json/markdown blocks with `#` comments stripped
  - every inline code span (`...`), as a multiset; commands, paths, and names are never translated
  - link targets, resolved relative to each file (so ko/ files may link one level deeper); the link from a document
    to its own twin in the other edition is ignored
Usage: scripts/i18n-check.py   Exit 1 on any mismatch, listing what differs.
"""
import re
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CODE_LANGS = {"bash", "json", "markdown"}  # compared line by line, `#` comments stripped; text, yaml, and python examples may translate their strings
DOCS = ["README.md", "AGENTS.md", "templates/gate-block.md", *sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / "docs").glob("*.md"))]


def shape(path: Path, lang_root: Path, twin: Path):
    text = path.read_text()
    body, fences, in_fence, lang, commands = [], 0, False, "", []
    for line in text.splitlines():
        if line.lstrip().startswith("```"):
            fences += 1
            in_fence = not in_fence
            lang = line.strip()[3:] if in_fence else ""
            continue
        if not in_fence:
            body.append(line)
        elif lang in CODE_LANGS:
            code = line.split(" #")[0].rstrip() if lang == "bash" else line.rstrip()
            if code and not code.lstrip().startswith("#"):
                commands.append(code)
    prose = "\n".join(body)
    links = Counter()
    for target in re.findall(r"\]\(([^)#\s]+)", prose):
        if re.match(r"[a-z]+:", target):
            links[target] += 1
            continue
        resolved = (path.parent / target).resolve()
        if resolved == twin.resolve():
            continue  # the language-switch link to the same document in the other edition
        try:
            links[resolved.relative_to(lang_root).as_posix()] += 1
        except ValueError:
            links[resolved.relative_to(ROOT).as_posix()] += 1
    return {
        "headings": [len(m) for m in re.findall(r"^(#+) ", prose, re.M)],
        "table rows": sum(1 for line in body if line.lstrip().startswith("|")),
        "list items": sum(1 for line in body if re.match(r"\s*([-*]|\d+\.) ", line)),
        "code blocks": fences // 2,
        "code block contents": commands,
        "inline code": Counter(re.findall(r"`([^`\n]+)`", prose)),
        "links": links,
    }


def main() -> int:
    problems = []
    for rel in DOCS:
        en, ko = ROOT / rel, ROOT / "ko" / rel
        if not ko.exists():
            problems.append(f"{rel}: missing ko/{rel}")
            continue
        a, b = shape(en, ROOT, ko), shape(ko, ROOT / "ko", en)
        for k in a:
            if a[k] == b[k]:
                continue
            if isinstance(a[k], Counter):
                only_en, only_ko = a[k] - b[k], b[k] - a[k]
                problems.append(f"{rel}: {k} differ; only in en: {dict(only_en)}; only in ko: {dict(only_ko)}")
            else:
                problems.append(f"{rel}: {k} differ; en {a[k]} / ko {b[k]}")
    extra = [p.relative_to(ROOT / "ko").as_posix() for p in (ROOT / "ko").rglob("*.md")] if (ROOT / "ko").exists() else []
    problems += [f"ko/{p}: no English original" for p in extra if p not in DOCS]
    for p in problems:
        print(p)
    print(f"[i18n-check] {len(DOCS)} documents, {len(problems)} mismatches")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
