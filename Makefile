SHELL := /bin/sh
BUILD_DIR := build
IPA_NAME := HeyDecrypt-unsigned.ipa

.PHONY: help ipa app engine-libs tweak verify-ipa clean

help:
	@echo "HeyDecrypt — standalone, on-device IPA decryption"
	@echo "  make ipa          Build dist/HeyDecrypt-<version>-unsigned.ipa with xtool"
	@echo "  make app          Build the .app bundle only (xtool dev build)"
	@echo "  make engine-libs  Rebuild Vendor/libunicorn.a + libheydecrypt_engine.a from pinned sources"
	@echo "  make tweak        Build Tweaks/NoCloudKit/NoCloudKit.dylib"
	@echo "  make verify-ipa   Verify dist/HeyDecrypt-unsigned.ipa structure"
	@echo "  make clean        Remove build outputs (keeps checked-in Vendor libs)"

ipa:
	./scripts/build_ipa.sh
	@echo "Wrote dist/$(IPA_NAME) — sign it with AltStore, SideStore, Feather, Sideloadly, or xtool."
	@echo "Compatibility copy: $(BUILD_DIR)/$(IPA_NAME)"

verify-ipa:
	python3 scripts/verify_ipa.py

app:
	xtool dev build

engine-libs:
	./scripts/build-ios-engine.sh

tweak:
	./scripts/build-tweak.sh
	@mkdir -p $(BUILD_DIR)
	cp Tweaks/NoCloudKit/NoCloudKit.dylib $(BUILD_DIR)/NoCloudKit.dylib

clean:
	rm -rf .build xtool .bsp $(BUILD_DIR) dist
