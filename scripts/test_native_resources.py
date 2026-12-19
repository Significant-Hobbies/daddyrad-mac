import tempfile
import unittest
from pathlib import Path

from native_resources import required_resource_bundles


class NativeResourceTests(unittest.TestCase):
    def test_release_bundles_ignore_unrelated_products_and_require_runtime_assets(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            expected = {
                "BrowserDaddy_BrowserDaddy.bundle": ["BrowserDaddyIcon.png", "BrowserDaddyScout.png", "Adult.txt", "Gambling.txt", "LICENSE.txt", "SOURCE.json"],
                "PerformanceDaddy_PerformanceDaddy.bundle": ["PageDoodles.png", "PerformanceDaddy.png"],
                "SaaSMakerUI_SaaSMakerUI.bundle": ["Fonts/Figtree.ttf"],
                "daddyrad_daddyrad.bundle": ["Review.png", "FieldDoctor.svg", "Tea.svg", "Garden.svg", "Kite.svg", "Stars.svg"],
            }
            for bundle, files in expected.items():
                for filename in files:
                    file = root / bundle / "Contents/Resources" / filename
                    file.parent.mkdir(parents=True, exist_ok=True)
                    file.touch()
            (root / "DeveloperPreviewTests.bundle").mkdir()
            self.assertEqual({b.name for b in required_resource_bundles(root)}, set(expected))
            resources = root / "PerformanceDaddy_PerformanceDaddy.bundle/Contents/Resources"
            (resources / "StorageDaddy.png").touch()
            with self.assertRaisesRegex(ValueError, "Stale artwork"):
                required_resource_bundles(root)
            (resources / "StorageDaddy.png").unlink()
            (root / "BrowserDaddy_BrowserDaddy.bundle/Contents/Resources/Adult.txt").unlink()
            with self.assertRaisesRegex(ValueError, "Adult.txt"):
                required_resource_bundles(root)


if __name__ == "__main__":
    unittest.main()
