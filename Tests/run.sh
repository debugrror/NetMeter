#!/bin/sh
# Compiles the pure logic, kernel reader, SNMP codec and store with the assertions in main.swift and runs them.
set -e
cd "$(dirname "$0")/.."
out="${TMPDIR:-/tmp}/netmeter-tests"
swiftc -Onone NetMeter/Logic.swift NetMeter/Kernel.swift NetMeter/SNMPCodec.swift NetMeter/UsageStore.swift \
  NetMeter/NetworkIdentity.swift Tests/main.swift -o "$out"
"$out"
