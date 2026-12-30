#!/bin/sh
# Xcode Cloud runs this after cloning. Xcode ships without the Metal compiler; this adds it.
set -eu
xcodebuild -downloadComponent MetalToolchain
