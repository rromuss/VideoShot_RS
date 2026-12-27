#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build
swiftc -swift-version 5 -target arm64-apple-macosx15.0 Sources/{Shortcut,Storage,Capture,Markup}.swift Tests/main.swift Tests/MarkupTests.swift -o build/RSChecks
build/RSChecks "$@"
