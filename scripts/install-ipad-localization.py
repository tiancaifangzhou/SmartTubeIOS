"""Expose the Swift package's Chinese catalog to main-bundle SwiftUI views in the iPad IPA."""
import plistlib
import sys
from pathlib import Path

app = Path(sys.argv[1])
lang = "zh-Hans"
table = Path(lang + ".lproj") / "Localizable.strings"
package = app / "SmartTubeIOS_SmartTubeIOS.bundle"
source = plistlib.loads((package / table).read_bytes())
for key in ["Home", "Library", "Settings", "Playback Speed", "Accent Color", "Chapters", "Set PIN"]:
    if not source.get(key) or source[key] == key:
        raise ValueError(f"Missing translation for {key}")

destination = app / table
destination.parent.mkdir(exist_ok=True)
existing = plistlib.loads(destination.read_bytes()) if destination.exists() else {}
existing.update(source)
destination.write_bytes(plistlib.dumps(existing, fmt=plistlib.FMT_BINARY))
# SwiftUI looks up literals in the main app by default. Explicit .module keys
# resolve in the package. Use the same fallback in both unsigned bundles.
for bundle in [app, package]:
    path = bundle / "Info.plist"
    info = plistlib.loads(path.read_bytes())
    info["CFBundleDevelopmentRegion"] = lang
    if bundle == app:
        info["CFBundleLocalizations"] = [lang]
    path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
print(f"Installed {len(source)} Chinese keys")
