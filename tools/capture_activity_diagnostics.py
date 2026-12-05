#!/usr/bin/env python3
"""Read-only capture. Does not launch the app or replace its Live Activity."""
import argparse
import datetime
import json
import pathlib
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True, help="Verified CoreDevice device identifier")
    parser.add_argument("--output", required=True, type=pathlib.Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    manifest = {"capturedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                "device": args.device, "operations": [], "installedApps": [], "crashIndex": []}
    def run(label, command):
        result = subprocess.run(["xcrun", "devicectl", *command, "--device", args.device],
                                capture_output=True, text=True, timeout=60)
        manifest["operations"].append({"label": label, "returnCode": result.returncode,
                                       "error": result.stderr.strip() if result.returncode else None})
        return result.returncode == 0
    captures = [
        ("app", "com.vinlumis.ios", "Library/Application Support/activity-diagnostics"),
        ("widget", "com.vinlumis.ios.liveactivity", "Library/Application Support/activity-diagnostics"),
        ("activity-status.json", "com.vinlumis.ios", "Library/Application Support/fleet-activity-status.json"),
    ]
    try:
        for name, bundle, source in captures:
            run(name, ["device", "copy", "from", "--domain-type", "appDataContainer",
                       "--domain-identifier", bundle, "--source", source,
                       "--destination", str(args.output / name)])
        with tempfile.TemporaryDirectory(prefix="vinlumis-activity-capture-") as temporary:
            apps = pathlib.Path(temporary) / "apps.json"
            if run("installed_version", ["device", "info", "apps", "--json-output", str(apps)]):
                manifest["installedApps"] = [app for app in json.loads(apps.read_text())["result"]["apps"]
                                             if app.get("bundleIdentifier") == "com.vinlumis.ios"]
            crashes = pathlib.Path(temporary) / "crashes.json"
            if run("crash_index", ["device", "info", "files", "--domain-type", "systemCrashLogs", "--json-output", str(crashes)]):
                manifest["crashIndex"] = [{"path": item["relativePath"], "modified": item["metadata"].get("lastModDate")}
                                          for item in json.loads(crashes.read_text())["result"]["files"]
                                          if "Vinlumis" in item["relativePath"] or "JetsamEvent" in item["relativePath"]]
    finally:
        (args.output / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2))
    failures = [item["label"] for item in manifest["operations"] if item["returnCode"]]
    print(json.dumps({"output": str(args.output), "failed": failures}, ensure_ascii=False))
    if failures:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
