"""The shared Liquid Glass interaction springs stay one source (stdlib only).

`Vendor/LAAKit/Sources/LAAKit/Motion/LAAInteractionMotion.swift` holds the
press, bar and week springs simulated on 2026-12-22 (a synthetic step settling
within 2 %; `docs/laa/motion/springs-20261222.json`) and adopted by the owner the
same day; they are not frame-measured on a device. The tab bar, the week strip, the
floating bars and the composer read them from there; a literal spring or a
`LAAMotionToken` spring at one of those call sites would split the source.
"""

import hashlib
import json
import os
import re
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
STUDY = os.path.join(ROOT, "docs/laa/motion/springs-20261222.json")
STUDY_SHA256 = "9af31c2a709fa25bc4ce29fd80388595ae3102498605c2b4cc06d67e9da38106"
TOKENS = os.path.join(ROOT, "Vendor/LAAKit/Sources/LAAKit/Motion/LAAInteractionMotion.swift")

# Call sites that must read the shared springs, with the roles each uses.
CALL_SITES = {
    "Vendor/LAAKit/Sources/LAAKit/TabBar/LAAGlassTabBar.swift": ["LAAInteractionMotion.animation(.bar"],
    "Vendor/LAAKit/Sources/LAAKit/Controls/LAAButtons.swift": [
        "LAAInteractionMotion.animation(.button", "LAAInteractionMotion.animation(.bar"],
    "Conduit/LAA/Design/LAAGlass.swift": [
        "SpringSpec(LAAInteractionMotion.button)", "SpringSpec(LAAInteractionMotion.bar)",
        "SpringSpec(LAAInteractionMotion.week)"],
    "Conduit/LAA/Today/LAATodayCalendarGlassViews.swift": [
        "LAAGlassMotion.crossFade(.week", "LAAGlassMotion.perform(.week", "LAAGlassMotion.spring(.bar"],
    "Conduit/LAA/Design/Transcript/LAAWorkingControl.swift": [
        "LAAGlassMotion.crossFade(.bar", "LAAGlassMotion.spring(.bar"],
    "Conduit/Views/Components/ComposerBar.swift": [
        "LAAGlassMotion.spring(.bar", "LAAGlassMotion.crossFade(.tactilePress"],
    "Conduit/Views/Components/GroupRoomComposer.swift": ["LAAGlassMotion.spring(.bar"],
    "Conduit/Views/ReadAloudPlayerBar.swift": ["LAAGlassMotion.spring(.bar"],
}

# Files whose every spring now comes from the shared source.
NO_LOCAL_SPRINGS = [
    "Vendor/LAAKit/Sources/LAAKit/TabBar/LAAGlassTabBar.swift",
    "Vendor/LAAKit/Sources/LAAKit/Controls/LAAButtons.swift",
    "Conduit/LAA/Today/LAATodayCalendarGlassViews.swift",
    "Conduit/LAA/Design/Transcript/LAAWorkingControl.swift",
]


def read(rel):
    with open(os.path.join(ROOT, rel), encoding="utf-8") as handle:
        return handle.read()


def strip_comments(source):
    return "\n".join(line.split("//", 1)[0] for line in source.splitlines())


class InteractionMotionSourceTests(unittest.TestCase):
    def test_study_copy_is_the_simulated_file(self):
        with open(STUDY, "rb") as handle:
            self.assertEqual(hashlib.sha256(handle.read()).hexdigest(), STUDY_SHA256)

    def test_tokens_equal_the_study(self):
        with open(STUDY, encoding="utf-8") as handle:
            study = json.load(handle)
        source = read(TOKENS)
        self.assertIn(STUDY_SHA256, source, "the token file names the study it came from")
        for role in ("button", "bar", "week"):
            match = re.search(
                r"public static let %s = Spring\(response: ([0-9.]+), dampingFraction: ([0-9.]+)\)" % role,
                source)
            self.assertIsNotNone(match, role)
            self.assertEqual(float(match.group(1)), study[role]["response"], role)
            self.assertEqual(float(match.group(2)), study[role]["dampingFraction"], role)

    def test_reduce_motion_cross_fade_is_150_ms(self):
        self.assertRegex(read(TOKENS), r"reducedCrossFadeDuration: Double = 0\.15\b")

    def test_call_sites_read_the_shared_springs(self):
        for rel, needles in CALL_SITES.items():
            source = read(rel)
            for needle in needles:
                self.assertIn(needle, source, "%s: %s" % (rel, needle))

    def test_no_local_springs_at_shared_call_sites(self):
        # A landing spring is `.spring(...)` or a spring token's response. Finger tracking
        # (`.interactiveSpring`, the tab lens following a drag) is not a landing and stays.
        local = re.compile(r"(?<!LAAGlassMotion)(?<!LAAInteractionMotion)\.spring\(|LAAMotionToken\.(snappy|soft|lively)\.response"
                           r"|LAAGlassMotion\.(spring|perform|crossFade)\(\.(snappy|soft)")
        for rel in NO_LOCAL_SPRINGS:
            hits = [line for line in strip_comments(read(rel)).splitlines() if local.search(line)]
            if rel.endswith("LAATodayCalendarGlassViews.swift"):
                # The mode dock's own content switch (`animate`) is not a week or bar interaction.
                hits = [line for line in hits if "LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion, work)" not in line]
            self.assertEqual(hits, [], rel)


if __name__ == "__main__":
    unittest.main()
