#!/bin/bash
# Build and run ScreenRecorder
cd "$(dirname "$0")"
echo "Building ScreenRecorder..."
swift build 2>&1 | grep -E "(error|Build complete)"
if [ $? -eq 0 ]; then
    echo "Launching ScreenRecorder..."
    .build/debug/ScreenRecorder
fi
