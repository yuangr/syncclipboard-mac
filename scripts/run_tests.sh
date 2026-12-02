#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_BUILD_DIR="$(mktemp -d /tmp/syncclipboard-tests.XXXXXX)"
trap '/usr/bin/ruby -e '\''require "fileutils"; FileUtils.remove_entry_secure(ARGV[0]) if File.directory?(ARGV[0])'\'' "$TEST_BUILD_DIR"' EXIT

swiftc -warnings-as-errors \
  -module-cache-path "$TEST_BUILD_DIR/module-cache" \
  "$DIR/Sources/Core/Models.swift" \
  "$DIR/Sources/Core/PasteboardFilter.swift" \
  "$DIR/Sources/Core/RimeSyncHelpers.swift" \
  "$DIR/Sources/Media/HashHelper.swift" \
  "$DIR/Sources/Storage/KeychainHelper.swift" \
  "$DIR/Sources/Storage/Preferences.swift" \
  "$DIR/Sources/Network/SyncHTTPClient.swift" \
  "$DIR/Sources/Network/WebDAVClient.swift" \
  "$DIR/Tests/ProtocolTests.swift" \
  -o "$TEST_BUILD_DIR/ProtocolTests"

"$TEST_BUILD_DIR/ProtocolTests"
