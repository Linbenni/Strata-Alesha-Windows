"""The desktop's Control catalog recognizes the fork's existing GSQ model, without a GPU or download."""
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

TERMINAL = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TERMINAL))
sys.path.insert(0, str(TERMINAL / "tools"))
from strata_control import qwen4_family as F, qwen4_fit as FIT
from strata_mcp import Strata, Tools


class GsqCatalog(unittest.TestCase):
    def test_full_strata_models_response_is_json_serializable(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            env = {"STRATA_DATA_DIR": str(root / "models"), "STRATA_MODELS_DIR": str(root / "models"),
                   "STRATA_COMPONENTS_DIR": str(root / "components"), "STRATA_STATE_DIR": str(root / "state"),
                   "STRATA_SETTINGS_FILE": str(root / "app-settings.json"), "STRATA_INSTALL_DIR": str(root / "install")}
            hardware = {"ram_gb": 256.0, "cpu": {"avx2": True}, "engine_vendor": "nvidia",
                        "gpus": [{"index": 0, "name": "RTX 3080 Ti", "vendor": "nvidia", "vram_gb": 12.0, "arch": "86", "usable": True}]}
            with mock.patch.dict(os.environ, env):
                app = Strata(root=root / "install", src=TERMINAL)
                with mock.patch.object(app, "hardware", return_value=hardware):
                    result = Tools(app).strata_models()
            json.dumps(result, allow_nan=False)
            family = next(f for f in result["families"] if f["family"] == F.FAMILY)
            row = next(s for s in family["sizes"] if s["id"] == F.model_key("GSQ-RCO-IQ3_XXS"))
            self.assertEqual(row["model"], "GSQ-RCO-IQ3_XXS")
            self.assertEqual(row["qwen4"]["mode"], "hybrid")

    def test_existing_snapshot_is_its_own_build_and_source(self):
        build = "GSQ-RCO-IQ3_XXS"
        self.assertIn(build, F.offered_builds("cuda"))
        self.assertEqual(F.GGUF_BUILDS, FIT.GGUF_QUANT_NAMES)
        self.assertEqual(F.model_key(build), "qwen4-35b-a3b-gsq-rco-iq3_xxs")
        self.assertEqual(F.build_of_model_name(F.model_key(build)), build)
        self.assertEqual(F.build_of_gguf_file("/models/" + F.gguf_trunk_view(build)), build)
        self.assertEqual(FIT.gguf_trunk_bytes(build), 15_537_914_144)
        self.assertEqual(FIT.gguf_ple_bytes(build), 11_520_258_240)
        self.assertEqual(F.gguf_files(build)["shard1"][2], "187f5736fdbb6e5a9446ac3b84f3f161a5c031fb29ebd0d413d62b7ed3d5457d")
        self.assertEqual(F.gguf_source(build)[0], "alesha-pro/Qwen4-35B-A3B-GSQ-RCO-Uncensored-GGUF")
        self.assertEqual(F.gguf_source(build, "shard2"), (F.GGUF_REPO, F.GGUF_REVISION))
        self.assertEqual(F.gguf_remote(build)["shard1"], F.gguf_files(build)["shard1"][0])

    def test_control_catalog_and_existing_native_config_are_ready(self):
        build = "GSQ-RCO-IQ3_XXS"
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            app = Strata(root=root, src=TERMINAL)
            row = app.qwen4_size(F.FAMILY, build)
            self.assertIsNotNone(row)
            self.assertEqual(row["format"], "gguf")
            self.assertEqual(row["label"], "GSQ-RCO-IQ3_XXS (alesha-pro GGUF)")
            limited = app.qwen4_fit_row(build, 256.0,
                [{"vendor": "nvidia", "vram_gb": 12.0, "arch": "86", "usable": True}], ctx=32768, vision=False)
            self.assertEqual(limited["mode"], "hybrid")  # The 16 GiB resident hint is not a 12 GiB-card refusal.
            engine, trunk, ple = root / "engine.exe", root / F.gguf_trunk_view(build), root / "ple.gguf"
            for path in (engine, trunk, ple):
                path.write_bytes(b"fixture")
            config = root / ("strata-" + F.model_key(build) + ".json")
            config.write_text(json.dumps({"model_name": F.model_key(build), "arch": F.ARCH, "exe": str(engine),
                "args": ["--native", str(trunk), "--ple-gguf", str(ple), "--max-context", "32768", "--kv", "int8"]}), encoding="utf-8")
            installed = app.describe_config(config, usage={"models": {}})
            self.assertEqual(installed["model"], F.model_key(build))
            self.assertTrue(installed["ready"])
            self.assertEqual(installed["context"], 32768)


if __name__ == "__main__":
    unittest.main()
