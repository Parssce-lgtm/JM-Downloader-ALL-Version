#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -version
device=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    match = re.search(r"\.iOS-(\d+(?:-\d+)*)$", runtime)
    if not match:
        continue
    version = tuple(map(int, match[1].split("-")))
    if version[0] < 16:
        continue
    for device in devices:
        if device.get("isAvailable", True) and device["name"].startswith("iPhone"):
            choices.append((version, device["state"] == "Booted", device["udid"]))
if not choices:
    sys.exit("No available iPhone simulator with iOS 16 or newer")
print(max(choices)[-1])
')
mkdir -p build
xcodebuild -project JMDownloader.xcodeproj -scheme JMDownloader -configuration Debug \
    -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
    -only-testing:JMDownloaderTests/DownloadCodeTests CODE_SIGNING_ALLOWED=NO test \
    | tee build/DownloadCodeTests.log
# An empty selection can return exit status zero.
grep -Eq "Test Case .*DownloadCodeTests.*testSharedProtocolVectors.* passed" build/DownloadCodeTests.log

