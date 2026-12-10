"""Offline checks for retired shared-editor services; never apply dotfiles."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]


class EditorServiceRetirementTests(unittest.TestCase):
    def test_no_shared_editor_units_or_socket_configuration(self):
        units = ROOT / "dot_config/systemd/exact_user"
        self.assertEqual(list(units.glob("neovim-server*")), [])
        self.assertEqual(list(units.glob("neovide-client*")), [])
        fish = (ROOT / "dot_config/fish/config.fish.tmpl").read_text()
        self.assertNotIn("neovide-client", fish)
        self.assertNotIn("SpawnNeovideWindow", fish)
        self.assertNotIn("6666", (ROOT / ".devcontainer/devcontainer.json").read_text())


if __name__ == "__main__":
    unittest.main()
