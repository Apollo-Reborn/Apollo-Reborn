#!/usr/bin/env python3
"""List the UI text a branch adds that has no entry in Resources/AppLanguage-en.json yet.

  new_strings.py [REF]     # compared with REF, default origin/main; --all: everything

Reads src/ (Objective-C, Logos and Swift), joins adjacent literals, and keeps the
ones that can reach the screen: no comments, log calls, class and selector
lookups, dictionary keys, identifiers or URLs. It guesses, so skip what never
shows. Printed as the catalog writes it: {0} for text, {#0} for a number.
See "Text in other languages" in src/settings/README.md.
"""

import argparse
import json
import os
import re
import subprocess

EXTENSIONS = (".m", ".xm", ".mm", ".swift", ".h")

# Calls whose string arguments never reach the screen.
NOT_UI_CALLS = {
    "ApolloLog", "ApolloLogVerbose", "NSLog", "os_log", "NSClassFromString", "objc_getClass",
    "NSSelectorFromString", "sel_registerName", "NSStringFromSelector", "ApolloCrashLog",
    "NSAssert", "NSCAssert", "dispatch_queue_create", "class_getInstanceVariable", "MSHookIvar",
    "NSNotificationName", "regularExpressionWithPattern", "predicateWithFormat", "imageNamed",
    "systemImageNamed", "objectForKey", "setObject:forKey", "stringForKey", "boolForKey",
    "integerForKey", "URLWithString", "fontWithName", "dateFormat", "setDateFormat",
    "stringByAppendingPathComponent", "addObserver", "postNotificationName", "componentsSeparatedByString",
    "isEqualToString", "hasPrefix", "hasSuffix", "containsString", "rangeOfString",
    "stringByReplacingOccurrencesOfString", "ApolloIvar", "characterSetWithCharactersInString",
}

LOG_NAME = re.compile(r"(?:^|_)(?:\w*Log\w*|os_log\w*|fprintf|printf)$")

# Argument labels that do (or do not) put text on screen.
UI_LABEL = re.compile(
    r"(title|text|message|footer|header|subtitle|detail|placeholder|prompt|label|hint|caption|"
    r"description|body|summary|status|name|reason|button|value|heading|note|copy|toast|error)$", re.I)
NOT_UI_LABEL = re.compile(
    r"(key|keys|identifier|identifiers|path|image|icon|symbol|named|url|scheme|selector|"
    r"class|domain|type|types|queue|format|regex|pattern|asset|resource|token|event|route|"
    r"feature|tag|header(?:field)?|httpheaderfield|category|glyph|symbolname|imagename|iconname|"
    r"systemimage|systemname|provider|mode|code|slug|rowid|id)$", re.I)

WORD = re.compile(r"[A-Za-z]{2,}")


def strip_comments(text):
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            j = i + 1
            while j < n and text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            out.append(text[i:j + 1])
            i = j + 1
        elif c == "'" and i + 2 < n and (text[i + 1] == "\\" or text[i + 2] == "'"):
            j = i + 1
            while j < n and text[j] != "'":
                j += 2 if text[j] == "\\" else 1
            out.append(text[i:j + 1])
            i = j + 1
        elif text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            out.append(" " * (j - i))
            i = j
        elif text.startswith("/*", i):
            j = text.find("*/", i)
            j = n if j < 0 else j + 2
            out.append(re.sub(r"[^\n]", " ", text[i:j]))
            i = j
        else:
            out.append(c)
            i += 1
    return "".join(out)


ESCAPES = {"n": "\n", "t": "\t", '"': '"', "\\": "\\", "'": "'", "r": "\r", "0": "\0", "?": "?"}


def unescape(raw):
    out, i = bytearray(), 0
    while i < len(raw):
        c = raw[i]
        if c != "\\":
            out += c.encode("utf-8")
            i += 1
            continue
        d = raw[i + 1] if i + 1 < len(raw) else ""
        if d == "x":
            m = re.match(r"[0-9a-fA-F]{1,2}", raw[i + 2:])
            if m:
                out.append(int(m.group(0), 16))
                i += 2 + len(m.group(0))
                continue
        if d in "uU":
            m = re.match(r"\{([0-9a-fA-F]+)\}", raw[i + 2:])
            if m:
                out += chr(int(m.group(1), 16)).encode("utf-8")
                i += 2 + len(m.group(0))
                continue
            size = 4 if d == "u" else 8
            try:
                out += chr(int(raw[i + 2:i + 2 + size], 16)).encode("utf-8")
            except (ValueError, UnicodeEncodeError):
                return None
            i += 2 + size
            continue
        out += ESCAPES.get(d, d).encode("utf-8")
        i += 2
    try:
        return out.decode("utf-8")
    except UnicodeDecodeError:
        return None


LITERAL = re.compile(r'@?"((?:[^"\\\n]|\\.|\\\n)*)"')


def context(text, pos):
    """(names of the enclosing calls, label right before the literal, code just before it)."""
    calls, depth, i = [], 0, pos - 1
    limit = max(0, pos - 6000)
    in_str = False
    label = None
    before = text[max(0, pos - 160):pos]
    m = re.search(r"([A-Za-z_]\w*)\s*:\s*(?:\([^()]*\)\s*)?$", before)
    if m:
        label = m.group(1)
    else:
        m = re.search(r"([A-Za-z_][\w.]*)\s*(?:=|\+=|==)\s*(?:[^;=]*\?\s*)?$", before)
        if m:
            label = m.group(1).split(".")[-1]
    while i > limit and len(calls) < 5:
        c = text[i]
        if c == '"' and text[i - 1] != "\\":
            in_str = not in_str
        elif in_str:
            pass
        elif c in ")]}":
            depth += 1
        elif c in "([{":
            if depth:
                depth -= 1
            else:
                if c == "(":
                    m = re.search(r"([A-Za-z_%][\w]*)\s*$", text[max(0, i - 80):i])
                    calls.append(m.group(1) if m else "(")
                elif c == "[":
                    seg = text[i + 1:pos]
                    m = re.findall(r"([A-Za-z_]\w*)\s*:", re.sub(r'"(?:[^"\\]|\\.)*"', '""', seg))
                    calls.append(":".join(m[-1:]) if m else "[")
                else:
                    break
        elif c == ";" and depth == 0:
            break
        i -= 1
    return calls, label, before


def looks_like_text(s):
    if not WORD.search(s) or len(s) > 1500:
        return False
    if re.search(r"https?://\S+$", s) and " " not in s:
        return False
    if re.fullmatch(r"[a-z0-9_.\-/:%@]+", s):
        return False
    if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", s) and (
            "_" in s or re.search(r"[a-z][A-Z]", s) or s.isupper() and len(s) > 5):
        return False
    if re.search(r"[{}<>]|\\\\|\(\?|=\"|;\s*$|&&|\$\d|function\s*\(|:\s*#|\bquery\b\s*[A-Z]", s):
        return False
    if re.match(r"^[@\-+_]", s) and " " not in s:
        return False
    return True


def verdict(s, calls, label):
    if not looks_like_text(s):
        return None
    for name in calls:
        if name in NOT_UI_CALLS or LOG_NAME.search(name):
            return None
    if label and label.endswith("WithFormat"):
        label = None  # says nothing about where the text goes
    if label and NOT_UI_LABEL.search(label) and label.lower() not in ("header",):
        return None
    if " " in s.strip():
        first = s.lstrip(" “\"'(•·")[:1]
        if first.isupper() or first.isdigit() or first in "%@“…–—" or (label and UI_LABEL.search(label)):
            return label or "text"
        return "maybe"
    if label and UI_LABEL.search(label) and s[:1].isupper():
        return label
    return "maybe" if s[:1].isupper() else None


def extract(files):
    """files: (name, source) pairs."""
    found = {}
    for path, source in files:
        if not path.endswith(EXTENSIONS) or "generated" in path:
            continue
        text = strip_comments(source)
        pos = 0
        while True:
            m = LITERAL.search(text, pos)
            if not m:
                break
            start, raw = m.start(), m.group(1)
            line = text.rfind("\n", 0, start) + 1
            if re.match(r"\s*#\s*(import|include|pragma|error|warning)", text[line:start]):
                pos = m.end()
                continue
            end = m.end()
            while True:
                n = re.compile(r'\s*@?"((?:[^"\\\n]|\\.)*)"').match(text, end)
                if not n:
                    break
                raw += n.group(1)
                end = n.end()
            pos = end
            swift = path.endswith(".swift")
            if not swift and text[start] != "@":
                continue
            value = unescape(raw)
            if not value:
                continue
            calls, label, _ = context(text, start)
            why = verdict(value, calls, label)
            after = text[end:end + 3].lstrip()
            if why and after.startswith(":") and label is None:
                why = None  # dictionary key
            if why:
                entry = found.setdefault(value, {"s": value, "why": why, "at": []})
                if entry["why"] == "maybe" and why != "maybe":
                    entry["why"] = why
                if len(entry["at"]) < 3:
                    entry["at"].append("%s:%d" % (path, text.count("\n", 0, start) + 1))
    return list(found.values())


FORMAT = re.compile(r"%(?:(\d+)\$)?[-+ 0#]*[\d.*]*(?:hh|h|ll|l|q|z|t|j)?([@dDiuUxXoOfFeEgGcCsSaAp%])")


def catalog_key(text):
    count = 0

    def placeholder(match):
        nonlocal count
        if match.group(2) == "%":
            return "%"
        index = int(match.group(1)) - 1 if match.group(1) else count
        count += 1
        return ("{%d}" if match.group(2) in "@sScC" else "{#%d}") % index

    return FORMAT.sub(placeholder, text).strip()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("ref", nargs="?", default="origin/main")
    parser.add_argument("--all", action="store_true", help="ignore REF")
    args = parser.parse_args()
    root = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
    with open(os.path.join(root, "Resources", "AppLanguage-en.json"), encoding="utf-8") as catalog:
        known = {catalog_key(key) for key in json.load(catalog)}

    def git(*command, check=True):
        result = subprocess.run(["git", "-C", root, *command], capture_output=True, check=check)
        return result.stdout.decode("utf-8", "replace")

    if args.all:
        paths = git("ls-files", "--cached", "--others", "--exclude-standard", "src").split("\n")
    else:
        paths = (git("diff", "--name-only", args.ref, "--", "src") + git("ls-files", "--others", "--exclude-standard", "src")).split("\n")
        # A path that is new here simply has no older version.
        known |= {catalog_key(entry["s"]) for entry in extract((path, git("show", args.ref + ":" + path, check=False)) for path in paths if path)}
    sources = []
    for path in sorted(set(paths)):
        if path and os.path.exists(os.path.join(root, path)):
            with open(os.path.join(root, path), encoding="utf-8", errors="replace") as file:
                sources.append((path, file.read()))
    for entry in extract(sources):
        key = catalog_key(entry["s"])
        if key and key not in known:
            print("%s\n    %s" % (json.dumps(key, ensure_ascii=False), ", ".join(entry["at"])))
