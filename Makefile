SDK := $(shell xcrun --sdk iphoneos --show-sdk-path)
TARGET := arm64-apple-ios16.0

all: LCAppUpdates.dylib

Bootstrap.o: Sources/Bootstrap.m
	xcrun clang -target $(TARGET) -isysroot $(SDK) -fobjc-arc -O2 -c $< -o $@

LCAppUpdates.dylib: Sources/LCAppUpdates.swift Bootstrap.o
	xcrun swiftc -emit-library -target $(TARGET) -sdk $(SDK) -O \
		-module-name LCAppUpdates \
		-Xlinker -install_name -Xlinker @rpath/LCAppUpdates.dylib \
		Sources/LCAppUpdates.swift Bootstrap.o \
		-framework Foundation -framework UIKit -framework SwiftUI -framework Combine \
		-o $@ || { echo "::error::build failed"; exit 1; }
	codesign --force --sign - $@
	ls -lh $@

clean:
	rm -f Bootstrap.o LCAppUpdates.dylib
