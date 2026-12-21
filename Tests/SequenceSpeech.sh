#!/bin/zsh -f
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
# Optional smoke test using only installed voices and speech models.
# Pass the source tree as argument 1 if running a copy outside Tests/.
set -euo pipefail
umask 077
root=${1:-${0:A:h:h}}
root=${root:A}
src=$root/Sources/VideoNest
scratch=$(mktemp -d /private/tmp/vn-local-captions.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
xcrun swiftc -swift-version 6 -target arm64-apple-macosx27.0 -module-cache-path "$scratch/modules" \
    "$src"/{SequenceText,SequenceAutoCaptions,NLEAudioMixer,NLEModel,Analysis77,Ramp77,StudioMotion77,NLEDocument,NLERevisionFile,CacheStamp}.swift \
    "$src"/Camera/ExportDestination.swift "$root/Tests/SequenceSpeechChecks.swift" -o check
./check > models
cat models
say -v '?' > voices
function probe_installed_speech {
    local locale=$1 model=$2 voice=$3 phrase=$4
    if ! grep -Fxq "$locale $model" models || ! grep -q "^$voice .* $locale " voices; then
        print "SKIP $locale $model or $voice unavailable"
        return
    fi
    print "Source ($voice) $phrase"
    say -v "$voice" -o "$locale.aiff" "$phrase"
    ./check "$locale" "$model" "$locale.aiff"
    afconvert -f WAVE -d LEI16@48000 -c 2 "$locale.aiff" "$locale.wav"
    ./check "$locale" "$model" "$locale.wav"
}
probe_installed_speech en_US Speech Samantha 'Welcome to the video studio. This short recording tests local captions. The sky is blue and the grass is green.'
probe_installed_speech sv_SE Dictation Alva 'Välkommen till vår studio. Den här korta inspelningen testar lokala undertexter. Himlen är blå och gräset är grönt.'
