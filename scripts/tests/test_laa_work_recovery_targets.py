"""Regression coverage for the Work recovery text actions' touch targets.

The text-only recovery buttons in the Work session detail, message form and
held-message row go through LAAWorkTextAction, whose label grows to the 44 pt
touch target on iPhone (DESIGN: タップ領域は 44×44pt以上). The three
confirmationDialog actions (confirmSent, restoreDraft, hold) stay
system-rendered Buttons on purpose.

Set LAA_WORK_RECOVERY_SWIFT_ROOT to a directory holding the same relative
Swift paths to check a copy of the sources (used to prove the test fails on
a regression without touching the repository).
"""

import os
import re
import unittest

SCRIPTS_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO_ROOT = os.path.dirname(SCRIPTS_DIR)

PARTS = "Conduit/LAA/Work/LAAWorkSessionParts.swift"
FORM = "Conduit/LAA/Work/LAAWorkMessageForm.swift"
DETAIL = "Conduit/LAA/Work/LAAWorkSessionDetail.swift"
SWIFT_FILES = (PARTS, FORM, DETAIL)

# System-rendered confirmationDialog actions: intentionally bare Buttons.
SYSTEM_DIALOG_ACTIONS = frozenset({"confirmSent", "restoreDraft", "hold"})

# The 11 text-only recovery actions and the file each one lives in.
TEXT_ACTIONS = {
    PARTS: ("heldResend", "heldWithdraw"),
    FORM: ("checkSuccessor", "resendSameID", "resolveSend",
           "openPendingDecision", "refreshStatus"),
    DETAIL: ("reconnect", "cancel", "retry", "dismissStopNotice"),
}

BARE_BUTTON = re.compile(r"\bButton\(\s*LAACopy\.WorkTab\.(\w+)")
TEXT_ACTION = r"\bLAAWorkTextAction\(\s*title:\s*LAACopy\.WorkTab\.{name}\b"
STRUCT_DECL = re.compile(r"\bstruct\s+LAAWorkTextAction\b")
MAC_CATALYST_IF = re.compile(r"^\s*#if\s+targetEnvironment\(macCatalyst\)\s*$", re.MULTILINE)


def strip_comments(source):
    """Blank // and /* */ comments, keeping line structure and string literals."""
    out = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        if ch == '"':
            # Copy the string literal verbatim (handles \" escapes).
            out.append(ch)
            i += 1
            while i < n:
                out.append(source[i])
                if source[i] == "\\" and i + 1 < n:
                    out.append(source[i + 1])
                    i += 2
                    continue
                if source[i] == '"':
                    i += 1
                    break
                i += 1
            continue
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            while i < n and source[i] != "\n":
                i += 1
            continue
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            i += 2
            while i + 1 < n and not (source[i] == "*" and source[i + 1] == "/"):
                if source[i] == "\n":
                    out.append("\n")
                i += 1
            i += 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def struct_body(source, name):
    """Return the text between the braces of `struct <name> { ... }`, or None."""
    match = re.search(r"\bstruct\s+" + re.escape(name) + r"\b", source)
    if not match:
        return None
    start = source.find("{", match.end())
    if start < 0:
        return None
    depth = 0
    i = start
    n = len(source)
    while i < n:
        ch = source[i]
        if ch == '"':
            i += 1
            while i < n:
                if source[i] == "\\":
                    i += 2
                    continue
                if source[i] == '"':
                    break
                i += 1
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return source[start + 1:i]
        i += 1
    return None


def load_sources(root):
    sources = {}
    for relpath in SWIFT_FILES:
        with open(os.path.join(root, relpath), encoding="utf-8") as handle:
            sources[relpath] = strip_comments(handle.read())
    return sources


def find_problems(sources):
    """Return a list of human-readable problems; empty means the guard passes."""
    problems = []

    # (a) LAAWorkTextAction exists and grows its label outside the Mac branch.
    parts = sources.get(PARTS, "")
    body = struct_body(parts, "LAAWorkTextAction")
    if body is None:
        problems.append(
            "{0}: struct LAAWorkTextAction is missing".format(PARTS))
    else:
        if ".laaControlHitTarget()" not in body:
            problems.append(
                "{0}: LAAWorkTextAction body does not apply .laaControlHitTarget()".format(PARTS))
        mac_if = MAC_CATALYST_IF.search(body)
        if not mac_if:
            problems.append(
                "{0}: LAAWorkTextAction body has no #if targetEnvironment(macCatalyst) branch".format(PARTS))
        else:
            rest = body[mac_if.end():]
            else_match = re.search(r"^\s*#else\s*$", rest, re.MULTILINE)
            endif_match = re.search(r"^\s*#endif\s*$", rest, re.MULTILINE)
            if not else_match or not endif_match or endif_match.start() < else_match.end():
                problems.append(
                    "{0}: LAAWorkTextAction #if targetEnvironment(macCatalyst) has no #else/#endif pair".format(PARTS))
            else:
                mac_branch = rest[:else_match.start()]
                phone_branch = rest[else_match.end():endif_match.start()]
                if ".laaControlHitTarget()" in mac_branch:
                    problems.append(
                        "{0}: LAAWorkTextAction applies .laaControlHitTarget() inside the macCatalyst branch".format(PARTS))
                if ".laaControlHitTarget()" not in phone_branch:
                    problems.append(
                        "{0}: LAAWorkTextAction does not apply .laaControlHitTarget() outside the macCatalyst branch".format(PARTS))

    # (b) Only the three system confirmationDialog actions remain bare Buttons.
    for relpath in SWIFT_FILES:
        for match in BARE_BUTTON.finditer(sources.get(relpath, "")):
            name = match.group(1)
            if name not in SYSTEM_DIALOG_ACTIONS:
                problems.append(
                    "{0}: Button(LAACopy.WorkTab.{1}) is a bare text button; use LAAWorkTextAction".format(relpath, name))

    # (c) Each of the 11 recovery actions goes through LAAWorkTextAction.
    for relpath, names in TEXT_ACTIONS.items():
        source = sources.get(relpath, "")
        for name in names:
            pattern = re.compile(TEXT_ACTION.format(name=re.escape(name)))
            if not pattern.search(source):
                problems.append(
                    "{0}: LAAWorkTextAction(title: LAACopy.WorkTab.{1}) is missing".format(relpath, name))

    return problems


class RecoveryTargetTests(unittest.TestCase):
    def test_repository_recovery_actions_use_the_touch_target_wrapper(self):
        root = os.environ.get("LAA_WORK_RECOVERY_SWIFT_ROOT") or REPO_ROOT
        problems = find_problems(load_sources(root))
        self.assertEqual(problems, [], "\n".join(problems))

    def test_bare_recovery_button_is_reported_with_file_and_identifier(self):
        sources = load_sources(REPO_ROOT)
        sources[DETAIL] = sources[DETAIL].replace(
            "LAAWorkTextAction(title: LAACopy.WorkTab.retry)",
            "Button(LAACopy.WorkTab.retry)", 1)
        problems = find_problems(sources)
        self.assertTrue(any(DETAIL in p and "retry" in p for p in problems), problems)

    def test_missing_wrapper_is_reported_with_file_and_identifier(self):
        sources = load_sources(REPO_ROOT)
        sources[FORM] = sources[FORM].replace(
            "LAAWorkTextAction(title: LAACopy.WorkTab.refreshStatus",
            "LAAWorkTextAction(title: LAACopy.WorkTab.otherStatus", 1)
        problems = find_problems(sources)
        self.assertTrue(any(FORM in p and "refreshStatus" in p for p in problems), problems)

    def test_hit_target_inside_mac_branch_is_reported(self):
        sources = load_sources(REPO_ROOT)
        sources[PARTS] = sources[PARTS].replace(
            "            Text(verbatim: title)\n            #else\n            Text(verbatim: title).laaControlHitTarget()",
            "            Text(verbatim: title).laaControlHitTarget()\n            #else\n            Text(verbatim: title)", 1)
        problems = find_problems(sources)
        self.assertTrue(any(PARTS in p and "LAAWorkTextAction" in p for p in problems), problems)


if __name__ == "__main__":
    unittest.main()
