"""Resolve the SwiftPM resource bundles used by the unified application."""
from pathlib import Path


def required_resource_bundles(products: Path) -> list:
    required = {
        "BrowserDaddy_BrowserDaddy": ("BrowserDaddyIcon.png", "BrowserDaddyScout.png", "Adult.txt", "Gambling.txt", "LICENSE.txt", "SOURCE.json"),
        "PerformanceDaddy_PerformanceDaddy": ("PerformanceDaddy.png", "PageDoodles.png"),
        "SaaSMakerUI_SaaSMakerUI": ("Fonts/Figtree.ttf",),
        "daddyrad_daddyrad": ("FieldDoctor.svg", "Review.png", "Tea.svg", "Garden.svg", "Kite.svg", "Stars.svg"),
    }
    bundles = []
    for name, files in required.items():
        bundle = products / (name + ".bundle")
        resources = bundle / "Contents/Resources"
        if not resources.is_dir():
            resources = bundle
        for filename in files:
            if not (resources / filename).is_file():
                raise ValueError(f"Missing release resource: {bundle.name}/{filename}")
        if name == "PerformanceDaddy_PerformanceDaddy" and (resources / "StorageDaddy.png").exists():
            raise ValueError(f"Stale artwork in {bundle.name}. Rebuild the package in a clean build directory.")
        bundles.append(bundle)
    return bundles
