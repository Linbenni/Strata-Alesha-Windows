"""Regression checks for keeping the existing official installation and models intact."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]


class IndependentInstaller(unittest.TestCase):
    def test_uninstall_never_deletes_official_profile_or_shared_model_directories(self):
        template = (ROOT / 'app/desktop/src-tauri/nsis/installer.nsi').read_text(encoding='utf-8')
        for root in ('LOCALAPPDATA', 'APPDATA', 'PROFILE', 'DOCUMENTS'):
            self.assertNotRegex(template, rf'(?im)^\s*(?:RMDir|Delete)\b[^\r\n]*\${root}\\')
        self.assertNotRegex(template, r'(?im)^\s*RMDir\s+/r[^\r\n]*\\[Mm]odels\b')
        self.assertNotIn('DeleteAppDataCheckbox', template)

    def test_installer_and_process_identity_are_distinct(self):
        config = json.loads((ROOT / 'app/desktop/src-tauri/tauri.conf.json').read_text(encoding='utf-8'))
        self.assertNotEqual(config['identifier'], 'ai.strata.desktop')
        self.assertNotEqual(config['productName'], 'Strata')
        cargo = (ROOT / 'app/desktop/src-tauri/Cargo.toml').read_text(encoding='utf-8')
        name = re.search(r'^name\s*=\s*"([^"]+)"', cargo, re.M).group(1)
        self.assertNotEqual(name, 'strata-desktop')


if __name__ == '__main__':
    unittest.main()
