#!/usr/bin/env python3
"""Run privacy-hook checks against disposable Git repositories, never user saves."""
import os
import json
import struct
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from check_commit_message import valid_subject
from check_staged import allowed_path, content_issues, blob_issues, ART_HASHES

ROOT = Path(__file__).resolve().parent.parent


class GitPrivacyTests(unittest.TestCase):
    def test_only_reviewed_game_art_is_allowed(self):
        for path in ART_HASHES:
            self.assertTrue(allowed_path(path))
            self.assertEqual(blob_issues(path, (ROOT / path).read_bytes()), [])
            self.assertEqual(blob_issues(path, b"unreviewed"), ["unreviewed-game-art"])
        self.assertFalse(allowed_path("BM/Resources/MatchArt/private.png"))
        self.assertFalse(allowed_path("qa/screenshot.png"))

    def test_portrait_stadium_manifest_is_pinned_without_allowing_qa_images(self):
        root = "BM/Resources/MatchArt/PortraitStadiums/"
        data = (ROOT / (root + "venues.json")).read_bytes()
        self.assertEqual(blob_issues(root + "venues.json", data), [])
        catalog = json.loads(data)
        self.assertEqual(catalog["version"], 275)
        self.assertEqual(len(catalog["venues"]), 90)
        self.assertEqual(len(catalog["aliases"]), 40)
        for venue in catalog["venues"].values():
            self.assertEqual(ART_HASHES[root + venue["asset"]], venue["sha256"])
        self.assertFalse(allowed_path(root + "venues/private.jpg"))
        self.assertFalse(allowed_path(root + "venues/hs-ref-999.png"))
        self.assertFalse(allowed_path(root + "screenshot.png"))

    def test_wide_stadium_manifest_is_pinned_and_unknown_images_stay_blocked(self):
        root = "BM/Resources/MatchArt/WideStadiums/"
        data = (ROOT / (root + "venues.json")).read_bytes()
        self.assertEqual(blob_issues(root + "venues.json", data), [])
        catalog = json.loads(data)
        self.assertEqual(len(catalog["venues"]), 90)
        self.assertEqual(len(catalog["aliases"]), 40)
        for venue in catalog["venues"].values():
            self.assertEqual(ART_HASHES[root + venue["asset"]], venue["sha256"])
        self.assertFalse(allowed_path(root + "venues/private.jpg"))
        self.assertFalse(allowed_path(root + "venues/hs-ref-999.jpg"))

    def test_named_app_icons_are_opaque_square_and_only_reviewed_catalogs_are_allowed(self):
        catalog = ROOT / "BM/Resources/Assets.xcassets"
        for name in ["AppIcon", "AppIconQA"]:
            icon = catalog / (name + ".appiconset")
            spec = json.loads((icon / "Contents.json").read_text())
            self.assertEqual(spec["images"], [{"filename": name + ".png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}])
            path = str((icon / (name + ".png")).relative_to(ROOT))
            blob = (ROOT / path).read_bytes()
            self.assertEqual(blob[:8], b"\x89PNG\r\n\x1a\n")
            self.assertEqual(struct.unpack(">IIBB", blob[16:26]), (1024, 1024, 8, 2))
            self.assertTrue(allowed_path(path))
            self.assertEqual(blob_issues(path, blob), [])
            self.assertTrue(allowed_path(str((icon / "Contents.json").relative_to(ROOT))))
        self.assertTrue(allowed_path("BM/Resources/Assets.xcassets/Contents.json"))
        self.assertTrue(allowed_path("BM.xcodeproj/xcshareddata/xcschemes/BM-QA.xcscheme"))
        for path in ["BM/Resources/Assets.xcassets/private.png", "BM/Resources/Assets.xcassets/AppIcon.appiconset/private.png", "BM/Resources/Assets.xcassets/Unknown.appiconset/Contents.json", "BM.xcodeproj/xcshareddata/xcschemes/Private.xcscheme"]:
            self.assertFalse(allowed_path(path), path)

    def test_management_assets_are_individually_reviewed_and_exported_at_two_scales(self):
        catalog = ROOT / "BM/Resources/Assets.xcassets"
        for name in ["Home", "Player", "Training", "Game", "Career"]:
            folder = catalog / ("Nav" + name + "V1.imageset")
            spec = json.loads((folder / "Contents.json").read_text())
            self.assertEqual({v["scale"] for v in spec["images"]}, {"2x", "3x"})
            for entry in spec["images"]:
                path = str((folder / entry["filename"]).relative_to(ROOT))
                blob = (ROOT / path).read_bytes()
                size = 28 * int(entry["scale"][0])
                self.assertEqual(struct.unpack(">IIBB", blob[16:26]), (size, size, 8, 6))
                self.assertEqual(blob_issues(path, blob), [])
            self.assertTrue(allowed_path(str((folder / "Contents.json").relative_to(ROOT))))
        backdrop = "BM/Resources/Assets.xcassets/ClubhouseV1.imageset/bg-clubhouse-v1.png"
        self.assertEqual(blob_issues(backdrop, (ROOT / backdrop).read_bytes()), [])
        self.assertFalse(allowed_path("BM/Resources/Assets.xcassets/ClubhouseV1.imageset/private.png"))
        self.assertFalse(allowed_path("BM/Resources/Assets.xcassets/Private.imageset/Contents.json"))

    def test_required_source_paths_only(self):
        for path in ["BM/App/BMApp.swift", "BMTests/CareerStoreTests.swift", "BM/Resources/schools.json",
                     "BM.xcodeproj/project.pbxproj", ".githooks/pre-commit",
                     "scripts/summarize_match_rendering.py", "scripts/test_match_rendering_summary.py",
                     "docs/implementation-history.md"]:
            self.assertTrue(allowed_path(path), path)
        for path in ["docs/private.md", "docs/screenshot.png", "qa/result.json", "scripts/private_export.py", "BM/Secrets/Credentials.swift", "BM/.env.swift", "BM/data.json",
                     "BM.xcodeproj/xcuserdata/user.xcuserdatad/UserInterfaceState.xcuserstate", "BM/avatar.png"]:
            self.assertFalse(allowed_path(path), path)

    def test_tool_metadata_and_generated_swift_are_not_source(self):
        for path in ["BM/.claude/config.swift", "BM/.omc/session.swift", "BM/.omx/session.swift",
                     "BM/.codex/state.swift", "BM/.worktrees/local/Test.swift", "BM/generated/Client.swift",
                     "BM/Domain/.private/Notes.swift", "BMTests/generated/Test.swift",
                     "BMUITests/.cache/Session.swift"]:
            self.assertFalse(allowed_path(path), path)
        self.assertTrue(allowed_path(".githooks/pre-commit"))
        self.assertTrue(allowed_path("BMTests/CareerStoreTests.swift"))
        self.assertTrue(allowed_path("AGENTS.md"))

    def test_secret_and_personal_values_are_detected(self):
        cases = [
            ("private-key", "-----BEGIN " + "PRIVATE KEY-----"),
            ("github-token", "ghp_" + "x" * 36),
            ("aws-access-id", "AKIA" + "A" * 16),
            ("credential-literal", "pass" + 'word = "not-a-real-credential"'),
            ("personal-home-path", "/" + "Users" + "/someone/project/"),
            ("email-address", "private" + "@" + "example.invalid"),
            ("signing-team", "DEVELOPMENT_" + "TEAM = ABC1234567;"),
        ]
        for kind, value in cases:
            self.assertIn(kind, content_issues(value.encode()), kind)
        self.assertEqual(content_issues(b"\x00binary"), ["binary-content"])

    def test_public_build_identifier_is_allowed(self):
        self.assertEqual(content_issues(b'PRODUCT_BUNDLE_IDENTIFIER = "dev.bm.career";'), [])

    def test_only_reviewed_public_support_declaration_is_allowed(self):
        address = ("jfmdr" + "@" + "naver.com").encode()
        declaration = b'    static let contactEmail = "' + address + b'"\n'
        path = "BM/UI/SupportInformationView.swift"
        self.assertEqual(blob_issues(path, declaration), [])
        self.assertIn("email-address", content_issues(declaration))
        self.assertIn("email-address", blob_issues("BM/Other.swift", declaration))
        self.assertIn("email-address", blob_issues(path, declaration * 2))
        self.assertIn("email-address", blob_issues(path, declaration.replace(b"contactEmail", b"privateEmail")))
        extra = b'let unrelated = "private' + b'@example.invalid"\n'
        self.assertIn("email-address", blob_issues(path, declaration + extra))

    def test_calendar_commit_subject(self):
        self.assertTrue(valid_subject("2026.10.19 iOS 기본 구조 테스트 커밋 작업 수행"))
        self.assertTrue(valid_subject("2028.02.29 선수 홈 작업 수행"))
        for subject in ["test commit", "2026.02.30 저장 작업 수행", "2026.10.19 작업 수행", "2026-10-19 저장 작업 수행"]:
            self.assertFalse(valid_subject(subject), subject)

    def test_ignore_and_hooks_block_forced_private_file(self):
        with tempfile.TemporaryDirectory(prefix="bm-git-hook-") as directory:
            repo = Path(directory)
            env = os.environ.copy()
            for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"]:
                env.pop(key, None)
            def git(*args):
                return subprocess.run(["git", *args], cwd=repo, env=env, capture_output=True)
            self.assertEqual(git("init", "-q").returncode, 0)
            git("config", "user.name", "Hook Test")
            git("config", "user.email", "hook" + "@" + "users.noreply.github.com")
            git("config", "core.hooksPath", ".githooks")
            shutil.copy(ROOT / ".gitignore", repo / ".gitignore")
            shutil.copytree(ROOT / ".githooks", repo / ".githooks")
            shutil.copytree(ROOT / "scripts", repo / "scripts", ignore=shutil.ignore_patterns("__pycache__"))
            (repo / "BM").mkdir()
            good = repo / "BM/Good.swift"; good.write_text("struct Safe {}\n")
            for path in ["qa/record.json", "BM/.env", "Signing.local.xcconfig", "BM/secrets/key.swift", "BM/db.store",
                         "BM/.claude/config.swift", "BM/Domain/.private/Notes.swift", "BM/.omc/session.swift",
                         "BM/.omx/session.swift", "BM/.codex/state.swift", "BM/.worktrees/local/Test.swift",
                         "BM/generated/Client.swift", "BM/local.sql", "BM/local.iml"]:
                self.assertEqual(git("check-ignore", "-q", path).returncode, 0, path)
            for path in ["BM/Good.swift", "BMTests/CareerStoreTests.swift", "AGENTS.md", "README.md",
                         ".githooks/pre-commit", ".githooks/commit-msg"]:
                self.assertEqual(git("check-ignore", "-q", path).returncode, 1, path)
            (repo / "qa").mkdir(); (repo / "qa/record.json").write_text("{}")
            git("add", "BM/Good.swift"); git("add", "-f", "qa/record.json")
            result = git("commit", "-m", "2026.10.19 검사 작업 수행")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b"not-in-source-allowlist", result.stderr)
            self.assertNotEqual(git("rev-parse", "--verify", "HEAD").returncode, 0)
            git("rm", "--cached", "qa/record.json")
            (repo / "BM/generated").mkdir()
            (repo / "BM/generated/Client.swift").write_text("struct Generated {}")
            git("add", "-f", "BM/generated/Client.swift")
            result = git("commit", "-m", "2026.10.19 검사 작업 수행")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b"not-in-source-allowlist", result.stderr)
            git("rm", "--cached", "BM/generated/Client.swift")
            value = "ghp_" + "z" * 36
            (repo / "BM/Hidden.swift").write_text('let key = "' + value + '"')
            git("add", "BM/Hidden.swift")
            result = git("commit", "-m", "2026.10.19 검사 작업 수행")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b"github-token", result.stderr)
            self.assertNotIn(value.encode(), result.stderr)
            git("rm", "--cached", "BM/Hidden.swift")
            self.assertNotEqual(git("commit", "-m", "wrong format").returncode, 0)
            self.assertEqual(git("commit", "-m", "2026.10.19 검사 작업 수행").returncode, 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
