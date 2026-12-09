"""The independent desktop's selected local Qwen4 engine never goes through the upstream feed."""
import hashlib
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))

from strata_control import engine_component as ec, feed, shape_engine, updater
from strata_control.targets import host_platform


class AleshaShapeEngine(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="alesha-pinned-engine-")
        self.addCleanup(self.temp.cleanup)
        self.components = Path(self.temp.name) / "components"
        self.place = shape_engine.root("q4_lite", self.components)
        self.folder = self.make_package("local-build", local=True)
        self.pin("local-build")
        for patch in (
            mock.patch.dict(os.environ, {"STRATA_ALESHA_FORK": "1"}),
            mock.patch.object(ec, "detect_backend", return_value=("cuda", "fixture")),
            mock.patch.object(ec, "cuda_archs_present", return_value=["sm_86"]),
            mock.patch.object(ec, "nvidia_driver_version", return_value="600.0"),
            mock.patch.object(ec, "runtime_version", return_value=None),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def make_package(self, name, *, local, arch="sm_86"):
        folder = self.place / "engine" / name
        folder.mkdir(parents=True)
        body = b"engine fixture: never executed"
        (folder / "strata.exe").write_bytes(body)
        manifest = {"schema_version": 2, "id": "strata-q4-lite", "name": "strata-q4-lite", "shape": "q4_lite",
                    "version": "0.1.74" if local else "0.1.99", "platform": host_platform(), "backend": "cuda", "archs": [arch],
                    "build_id": name, "entrypoint": "strata.exe", "local": local, "signature": None,
                    "files": [{"path": "strata.exe", "bytes": len(body), "sha256": hashlib.sha256(body).hexdigest()}]}
        (folder / "engine-component.json").write_text(json.dumps(manifest), encoding="utf-8")
        return folder

    def pin(self, name):
        state = self.place / ".updates" / "state.json"
        state.parent.mkdir(parents=True, exist_ok=True)
        state.write_text(json.dumps({"schema_version": 1, "engine": {"pinned": name}}), encoding="utf-8")

    def ensure_without_feed(self):
        lines = []
        with mock.patch.object(updater, "open_feed", side_effect=AssertionError("network/feed must not be opened")) as opened:
            result = shape_engine.ensure("q4_lite", "https://upstream.invalid/feed", components=self.components, emit=lines.append)
            opened.assert_not_called()
        return result, lines

    def test_uses_verified_pinned_local_build_even_with_a_newer_released_engine(self):
        self.make_package("released-build", local=False)
        result, lines = self.ensure_without_feed()
        self.assertEqual(result, self.folder / "strata.exe")
        self.assertEqual(lines, [])

    def test_missing_or_nonlocal_selection_does_not_fall_back_to_a_release(self):
        self.make_package("released-build", local=False)
        for name in ("missing-build", "..", "released-build"):
            self.pin(name)
            result, lines = self.ensure_without_feed()
            self.assertIsNone(result)
            self.assertIn("bundled Qwen4 engine", lines[0])

    def test_same_size_corruption_is_refused_without_feed_or_released_fallback(self):
        self.make_package("released-build", local=False)
        exe = self.folder / "strata.exe"
        exe.write_bytes(b"x" * exe.stat().st_size)
        result, lines = self.ensure_without_feed()
        self.assertIsNone(result)
        self.assertIn("missing, damaged or incompatible", lines[0])

    def test_incompatible_local_gpu_arch_is_refused_without_released_fallback(self):
        manifest_file = self.folder / "engine-component.json"
        manifest = json.loads(manifest_file.read_text(encoding="utf-8"))
        manifest["archs"] = ["sm_89"]
        manifest_file.write_text(json.dumps(manifest), encoding="utf-8")
        self.make_package("released-build", local=False)
        result, lines = self.ensure_without_feed()
        self.assertIsNone(result)
        self.assertIn("bundled Qwen4 engine", lines[0])

    def test_other_shapes_and_nonfork_preparation_keep_the_existing_feed_path(self):
        with mock.patch.object(updater, "open_feed", side_effect=feed.FeedError("fixture: feed unavailable")) as opened:
            self.assertIsNone(shape_engine.ensure("q4_mid", "https://upstream.invalid/feed", components=self.components,
                                                hardware={"backend": "cuda"}, emit=lambda _: None))
            opened.assert_called_once()
        with mock.patch.dict(os.environ, {"STRATA_ALESHA_FORK": "0"}), \
                mock.patch.object(updater, "open_feed", side_effect=feed.FeedError("fixture: feed unavailable")) as opened:
            self.assertEqual(shape_engine.ensure("q4_lite", "https://upstream.invalid/feed", components=self.components,
                                                hardware={"backend": "cuda"}, emit=lambda _: None), self.folder / "strata.exe")
            opened.assert_called_once()


if __name__ == "__main__":
    unittest.main()
