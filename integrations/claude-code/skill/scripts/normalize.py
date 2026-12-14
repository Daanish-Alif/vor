#!/usr/bin/env python3
"""Deterministic edit-block header normalizer (the validated rule shipped with profile c4.1).
Rule: for each `<<<<<<< SEARCH` line whose edit block has no `FILE:` header, look at the nearest preceding non-empty line,
skipping at most one code-fence line (``` or ```lang).  If that line, after stripping surrounding backticks, `**` and a
trailing colon, is EXACTLY a path in the given workspace file set, rewrite it to `FILE: <path>`.  Otherwise leave the answer
unchanged.  Never guesses a path, never edits code, never touches blocks that already have a FILE: header."""
import re
FENCE = re.compile(r"^\s*```[\w+-]*\s*$")
def normalize(answer: str, files: set):
    lines = answer.split("\n"); changes = []
    for i, l in enumerate(lines):
        if l.strip() != "<<<<<<< SEARCH": continue
        j = i - 1; fences = 0
        while j >= 0 and (lines[j].strip() == "" or FENCE.match(lines[j])):
            if FENCE.match(lines[j]): fences += 1
            if fences > 1: break
            j -= 1
        if j < 0 or fences > 1: continue
        prev = lines[j].strip()
        if prev.startswith("FILE:"): continue
        cand = prev.strip("*").strip().strip("`").strip().rstrip(":").strip("`").strip()
        if cand in files:
            lines[j] = "FILE: " + cand; changes.append((j + 1, prev, cand))
    out = "\n".join(lines)
    # the frozen EDIT_RE needs FILE: immediately followed by the SEARCH line: drop a single fence between them if present
    out = re.sub(r"(FILE: \S+)\n\s*```[\w+-]*\s*\n(<<<<<<< SEARCH)", r"\1\n\2", out)
    return out, changes
