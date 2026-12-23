#!/bin/bash
# Собирает mac-screen рядом с исходником
cd "$(dirname "$0")" && clang -O2 -fobjc-arc -framework Foundation -framework CoreGraphics -framework CoreAudio -F/System/Library/PrivateFrameworks -framework SkyLight mac-screen.m -o mac-screen.new && mv mac-screen.new mac-screen
