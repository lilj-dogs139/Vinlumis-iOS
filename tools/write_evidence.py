#!/usr/bin/env python3
"""Record local artifact hashes without accessing devices or credentials."""
import hashlib
import json
import plistlib
import subprocess
from datetime import datetime, timezone
from pathlib import Path

root = Path(__file__).resolve().parents[1]
project = root.parent
firmware = project / "firmware/NordicBLE"
out = root / "artifacts/v1"
out.mkdir(parents=True, exist_ok=True)
def digest(path):
    data = path.read_bytes()
    return dict(path=str(path.relative_to(project)), bytes=len(data), sha256=hashlib.sha256(data).hexdigest())
artifacts = [root/"artifacts/v1/Vinlumis-0.1.0-4-iphoneos-unsigned.zip"]
artifacts += sorted((firmware/"build_release/2.12.2").glob("*.signed.bin"))
sources = sorted((root/"Sources").rglob("*.swift"))
sources += sorted((firmware/"apps/bme_logger/src").glob("vinlumis_*.c"))
sources += [firmware/"apps/bme_logger/src/main.c", firmware/"apps/bme_logger/CMakeLists.txt"]
info = plistlib.loads((root/"build/Build/Products/Debug-iphoneos/Vinlumis.app/Info.plist").read_bytes())
report = dict(created_at=datetime.now(timezone.utc).isoformat(),
    app=dict(bundle_id=info["CFBundleIdentifier"], version=info["CFBundleShortVersionString"], build=info["CFBundleVersion"],
             device_build_signed=False, device_installed=False),
    firmware=dict(version="2.12.2", production_signed=True, locally_verified=True, flashed=False,
                  upstream_base=subprocess.check_output(["git","-C",str(firmware),"rev-parse","HEAD"],text=True).strip(),
                  working_tree_has_preexisting_changes=True),
    artifacts=[digest(p) for p in artifacts], sources=[digest(p) for p in sources],
    limitations=["No physical BLE session validation", "No phone installation", "No firmware flash", "No server publication"])
(out/"manifest.json").write_text(json.dumps(report,ensure_ascii=False,indent=2)+"\n")
print(json.dumps(dict(app=report["app"], artifacts=report["artifacts"]),ensure_ascii=False,indent=2))
