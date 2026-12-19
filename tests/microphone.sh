#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
movie="build/mic-$(uuidgen).mp4"
xcrun swiftc -target "$(uname -m)-apple-macosx15.0" -module-cache-path build/modcache \
  -import-objc-header App/Bridge.h App/{Models,CoreBridge,CaptureEngine,MicrophoneRecording}.swift \
  tests/microphone.swift -L target/release -llumare -o build/check-microphone
build/check-microphone "$movie"
python3 - "$movie" <<'PY'
import array, cmath, sys, subprocess
pcm = array.array("f", subprocess.check_output(["ffmpeg", "-v", "error", "-i", sys.argv[1], "-f", "f32le", "-"]))
for channel in range(2):
    samples = pcm[channel::2]
    assert abs(len(samples) - 144000) < 2048
    for second in range(3):
        part = samples[second*48000+9600:second*48000+38400]
        def amplitude(freq):
            return 2*abs(sum(v*cmath.exp(-2j*cmath.pi*freq*i/48000) for i,v in enumerate(part)))/len(part)
        mic, system, peak = amplitude(500), amplitude(1200), max(map(abs,part))
        print(channel, second, mic, system, peak)
        if second < 2:
            assert .095 < mic < .105 and abs(system - .05*second) < .005
        else:
            assert .8 < peak < 1
PY
