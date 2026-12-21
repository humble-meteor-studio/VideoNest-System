#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
umask 077
tests=${0:A:h}
src=$tests/../Sources/VideoNest
scratch=$(mktemp -d "${TMPDIR:-/tmp}/vn-delivery.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
mkdir home tmp
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "$src"/{Analysis77,Ramp77,StudioMotion77}.swift "$src"/NLE{Model,Import,AudioMixer,Picture,ExportJob,Writer}.swift "$src"/Camera/ExportDestination.swift \
    "$src"/SequenceDeliveryPlan.swift "$tests"/SequenceDeliveryPlanChecks.swift -o check
./check
