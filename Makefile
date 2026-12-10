APP := Muskey
BUILD := $(CURDIR)/build
BUNDLE := $(BUILD)/$(APP).app
INSTALL_DIR := /Applications
# A Developer ID signature keeps the System Audio Recording permission across rebuilds. An ad-hoc one resets it.
IDENTITY ?= Developer ID Application: Alin Panaitiu (RDDXV84A73)
MACOS := 26.0
TARGET := arm64-apple-macos$(MACOS)
VENDOR ?= $(CURDIR)/vendor

# Notarization needs the hardened runtime and a secure timestamp. Debug builds skip the timestamp, which needs the network.
TIMESTAMP ?= --timestamp=none
# The flags for testing exist only in builds made with `make` or `make install`, never in a release. DEBUG turns on
# the Debug-only parts of FeedbackKit.swift, like `muskey://feedback?test=send`, which every app shares.
DEV ?= -D MUSKEY_DEV -D DEBUG
SIGN = codesign --force --options runtime $(TIMESTAMP) --sign "$(IDENTITY)"

VERSION ?= $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist | sed -E 's/b[0-9]+$$//')
BETA ?=
FULL_VERSION := $(VERSION)$(if $(BETA),b$(BETA))
DELTAS ?= 5

all: $(BUNDLE)

# Essentia finds the key. It is linked statically, built without ffmpeg, yaml or fftw, with Accelerate for the FFT.
ESSENTIA := $(VENDOR)/essentia
ESSENTIA_COMMIT := 66a890f285d0e1988155c12d17a2068e406cdd90
ESSENTIA_LIB := $(ESSENTIA)/build/src/libessentia.a
EIGEN := $(shell brew --prefix eigen)/include/eigen3
CXXFLAGS := -std=c++17 -O2 -target $(TARGET) -I$(ESSENTIA)/src -I$(ESSENTIA)/src/essentia -I$(EIGEN) -DEIGEN_MPL2_ONLY -w

$(ESSENTIA):
	git init -q $@ && git -C $@ fetch -q --depth 1 https://github.com/MTG/essentia.git $(ESSENTIA_COMMIT) && git -C $@ checkout -q FETCH_HEAD

$(ESSENTIA_LIB): | $(ESSENTIA)
	cd $(ESSENTIA) && MACOSX_DEPLOYMENT_TARGET=$(MACOS) python3 waf configure --build-static --lightweight= --fft=ACCELERATE \
		&& MACOSX_DEPLOYMENT_TARGET=$(MACOS) python3 waf -j8

$(BUILD)/obj/ekshim.o: Sources/ekshim.cpp Sources/ekshim.h $(ESSENTIA_LIB)
	@mkdir -p $(@D)
	clang++ $(CXXFLAGS) -c $< -o $@

# Rubber Band 4.0.0 changes the pitch, built from its single-file unit with the vDSP FFT.
RUBBERBAND := $(VENDOR)/rubberband
RBFLAGS := -std=c++17 -O3 -target $(TARGET) -DNDEBUG -I$(RUBBERBAND)

RUBBERBAND_COMMIT := 1d95888bec3ae0a17c0c4af791810d5a63f6bc35

$(RUBBERBAND):
	git init -q $@ && git -C $@ fetch -q --depth 1 https://github.com/breakfastquay/rubberband.git $(RUBBERBAND_COMMIT) && git -C $@ checkout -q FETCH_HEAD

$(BUILD)/obj/rubberband.o: | $(RUBBERBAND)
	@mkdir -p $(@D)
	clang++ $(RBFLAGS) -w -c $(RUBBERBAND)/single/RubberBandSingle.cpp -o $@

$(BUILD)/obj/pitch.o: Sources/pitch.cpp Sources/pitch.h | $(RUBBERBAND)
	@mkdir -p $(@D)
	clang++ $(RBFLAGS) -c $< -o $@

# LAME writes MP3 for Save Song, which Core Audio can't. LGPL 2, linked statically from Homebrew's build
# (`brew install lame`), so nothing else is downloaded for it. Homebrew's LAME calls its decoder from the encoder, and
# the decoder is mpg123 (LGPL 2.1), which Homebrew installs with it.
LAME := $(shell brew --prefix lame 2>/dev/null)
LAME_LIB := $(LAME)/lib/libmp3lame.a
MPG123_LIB := $(shell brew --prefix mpg123 2>/dev/null)/lib/libmpg123.a

$(LAME_LIB):
	@echo "Save Song needs LAME for MP3: brew install lame" && exit 1

# whisper.cpp 1.9.6 turns speech into text with a time for each word, on the GPU through Metal. It is linked statically
# with the Metal shaders embedded, so the app needs no extra files next to it. GGML_NATIVE is off because it would tune
# the CPU code for the Mac that builds it, and a newer chip's instructions crash older Apple Silicon. OpenMP is off so
# the app never depends on a Homebrew libomp.
WHISPER := $(VENDOR)/whisper.cpp
WHISPER_COMMIT := 96ec4d9823e9d0211944172da35f9f29134af990
WHISPER_BUILD := $(WHISPER)/build
WHISPER_LIB := $(WHISPER_BUILD)/src/libwhisper.a
WHISPER_LIBS := $(WHISPER_LIB) $(addprefix $(WHISPER_BUILD)/ggml/src/,libggml.a libggml-base.a libggml-cpu.a \
	ggml-metal/libggml-metal.a ggml-blas/libggml-blas.a)
WHISPER_INCLUDES := -Xcc -I$(WHISPER)/include -Xcc -I$(WHISPER)/ggml/include

$(WHISPER):
	git init -q $@ && git -C $@ fetch -q --depth 1 https://github.com/ggml-org/whisper.cpp.git $(WHISPER_COMMIT) && git -C $@ checkout -q FETCH_HEAD

$(WHISPER_LIB): | $(WHISPER)
	cmake -S $(WHISPER) -B $(WHISPER_BUILD) -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
		-DCMAKE_OSX_DEPLOYMENT_TARGET=$(MACOS) -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
		-DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DGGML_CCACHE=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_TESTS=OFF \
		-DWHISPER_BUILD_SERVER=OFF
	cmake --build $(WHISPER_BUILD) --config Release --target whisper -j8

# Sparkle checks for updates. The release archive holds the framework and the appcast tools.
SPARKLE_VERSION := 2.10.1
SPARKLE_SHA256 := 1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
SPARKLE := $(VENDOR)/Sparkle-$(SPARKLE_VERSION)
SPARKLE_FRAMEWORK := $(BUNDLE)/Contents/Frameworks/Sparkle.framework

$(SPARKLE):
	@mkdir -p $(VENDOR)
	curl -fsSL -o $@.tar.xz https://github.com/sparkle-project/Sparkle/releases/download/$(SPARKLE_VERSION)/Sparkle-$(SPARKLE_VERSION).tar.xz
	echo "$(SPARKLE_SHA256)  $@.tar.xz" | shasum -a 256 -c -
	mkdir -p $@ && tar -xJf $@.tar.xz -C $@ && rm $@.tar.xz

# Sentry receives the crash, hang and error reports. The release archive holds the framework for every Apple platform:
# only the macOS one is kept, with the dSYM that names the frames inside it, and its code for Intel Macs is removed
# because Muskey runs only on Apple silicon. It is unpacked into a temporary folder first, so a download that stops
# halfway never leaves a folder that make takes as finished. The folder is dated when it is unpacked, so a new version rebuilds the app.
SENTRY_VERSION := 9.36.1
SENTRY_SHA256 := b0e91b571f4e9cd8a7f125c76aea77eafb8573207e1ffc6680c00ac2780c7242
SENTRY := $(VENDOR)/Sentry-$(SENTRY_VERSION)
SENTRY_FRAMEWORK := $(BUNDLE)/Contents/Frameworks/Sentry.framework
SENTRY_SLICE := Sentry-Dynamic.xcframework/macos-arm64_x86_64
APP_DSYM := $(BUILD)/$(APP).app.dSYM
# The app's binary is compiled apart from the bundle, so that a change to the web remote or the icon only copies files
# and signs the bundle again, instead of compiling the whole app.
APP_BIN := $(BUILD)/obj/$(APP)
# The flags of a test build, kept in a file that changes only when they do, so that switching between a test build and a
# release build compiles the app again.
DEV_FLAGS := $(BUILD)/obj/dev-flags
$(shell mkdir -p $(BUILD)/obj; echo '$(DEV)' | cmp -s - $(DEV_FLAGS) || echo '$(DEV)' > $(DEV_FLAGS))

$(SENTRY):
	rm -rf $@.tmp && mkdir -p $@.tmp
	curl -fsSL -o $@.tmp/sentry.zip https://github.com/getsentry/sentry-cocoa/releases/download/$(SENTRY_VERSION)/Sentry-Dynamic.xcframework.zip
	echo "$(SENTRY_SHA256)  $@.tmp/sentry.zip" | shasum -a 256 -c -
	cd $@.tmp && unzip -q sentry.zip '$(SENTRY_SLICE)/*'
	lipo $@.tmp/$(SENTRY_SLICE)/Sentry.framework/Versions/A/Sentry -thin arm64 -output $@.tmp/Sentry
	mv $@.tmp/Sentry $@.tmp/$(SENTRY_SLICE)/Sentry.framework/Versions/A/Sentry
	mv $@.tmp/$(SENTRY_SLICE) $@ && rm -rf $@.tmp && touch $@

# The key that the Send feedback window sends its reports with. It ships in the app, but stays out of this public
# repository: the first build reads it from 1Password into a gitignored file. A build without access to it gets an
# empty key, and the feedback server refuses its reports.
FEEDBACK_KEY_SWIFT := Sources/FeedbackKey.swift
FEEDBACK_KEY ?= Scripts/op-env.sh op read -n "op://Agent/Feedback keys/Muskey"

$(FEEDBACK_KEY_SWIFT):
	{ $(FEEDBACK_KEY) 2>/dev/null || true; } | python3 -I Scripts/feedback-key.py > $@

# Reads the song that is playing through the private MediaRemote framework. mediaremoted answers only code signed
# with a com.apple. identifier, so the helper is signed as one.
HELPER := com.apple.controlcenter.Muskey.NowPlaying

$(BUILD)/obj/$(HELPER): Helper/*.swift
	@mkdir -p $(@D)
	swiftc -O -target $(TARGET) Helper/*.swift -o $@

# Plays the songs that Muskey opens, as an app of its own, so that Now Playing and Muskey's taps hear it like any player.
PLAYER := Muskey Player
PLAYER_APP := $(BUNDLE)/Contents/Helpers/$(PLAYER).app

$(BUILD)/obj/player: Player/*.swift
	@mkdir -p $(@D)
	swiftc -O -target $(TARGET) Player/*.swift -o $@

# The `muskey` command line tool, which talks to the running app over its message port. Shared/ holds the requests,
# which the app compiles too. It is built as muskey-cli because the app's binary is obj/Muskey, and a Mac disk that
# ignores case takes obj/muskey for the same file: the app overwrote the tool, and `muskey` started a second Muskey.
$(BUILD)/obj/muskey-cli: CLI/*.swift Shared/*.swift
	@mkdir -p $(@D)
	swiftc -O -target $(TARGET) CLI/*.swift Shared/*.swift -o $@

# A build for testing has macOS keep the debug and info lines of Muskey's log on disk, through its Info.plist, so that
# `log show --debug` can read back what happened before anyone streamed the log. A release build leaves the levels to
# macOS and to Keep debug logs in Settings.
LOG_LEVEL_KEY := :OSLogPreferences:com.lowtechguys.Muskey:DEFAULT-OPTIONS:Level
KEEP_DEBUG_LOGS := /usr/libexec/PlistBuddy -c "Add $(LOG_LEVEL_KEY) dict" -c "Add $(LOG_LEVEL_KEY):Enable string Debug" \
	-c "Add $(LOG_LEVEL_KEY):Persist string Debug"

$(BUILD)/obj/Assets.car: muskey.icon/icon.json muskey.icon/Assets/*
	@mkdir -p $(@D)
	xcrun actool muskey.icon --compile $(@D) --app-icon muskey --platform macosx --target-device mac \
		--minimum-deployment-target $(MACOS) --output-partial-info-plist $(@D)/icon.plist >/dev/null

$(APP_BIN): $(DEV_FLAGS) $(FEEDBACK_KEY_SWIFT) Sources/*.swift Shared/*.swift Sources/*.h $(LAME_LIB) $(BUILD)/obj/ekshim.o $(BUILD)/obj/pitch.o $(BUILD)/obj/rubberband.o \
		$(WHISPER_LIB) $(SPARKLE) $(SENTRY)
	@mkdir -p $(@D)
	rm -rf $@ $@.dSYM
	# With -g, swiftc writes a dSYM next to the binary, which Sentry needs to name the functions in a crash or a hang.
	swiftc -O -g -target $(TARGET) $(DEV) -parse-as-library -import-objc-header Sources/bridge.h $(WHISPER_INCLUDES) -Xcc -I$(LAME)/include \
		-F $(SPARKLE) -F $(SENTRY) Sources/*.swift Shared/*.swift $(BUILD)/obj/ekshim.o $(BUILD)/obj/pitch.o $(BUILD)/obj/rubberband.o $(ESSENTIA_LIB) $(WHISPER_LIBS) $(LAME_LIB) $(MPG123_LIB) \
		-lc++ -framework Accelerate -framework Metal -framework MetalKit -framework Foundation -framework Sparkle -framework Sentry \
		-Xlinker -rpath -Xlinker @executable_path/../Frameworks \
		-o $@

$(BUNDLE): $(APP_BIN) $(DEV_FLAGS) Web/* Info.plist Muskey.entitlements \
		$(BUILD)/obj/$(HELPER) $(BUILD)/obj/player $(BUILD)/obj/muskey-cli Player/Info.plist $(BUILD)/obj/Assets.car $(SPARKLE) $(SENTRY)
	rm -rf $@ $(APP_DSYM)
	mkdir -p $@/Contents/MacOS $@/Contents/Helpers $@/Contents/Frameworks $@/Contents/Resources
	cp $(APP_BIN) $@/Contents/MacOS/$(APP)
	# The dSYM stays out of the bundle, and the bundle's binary drops its debug map, which holds the paths of the build
	# folders. The local symbols stay, so a sample of a hang still names Muskey's functions.
	ditto $(APP_BIN).dSYM $(APP_DSYM)
	strip -S $@/Contents/MacOS/$(APP)
	cp Info.plist $@/Contents/Info.plist
	$(if $(DEV),$(KEEP_DEBUG_LOGS) $@/Contents/Info.plist)
	cp $(BUILD)/obj/Assets.car $(BUILD)/obj/muskey.icns $@/Contents/Resources/
	ditto Web $@/Contents/Resources/Web
	cp muskey.icon/Assets/icon.png $@/Contents/Resources/Web/app-icon.png
	ditto $(SPARKLE)/Sparkle.framework $(SPARKLE_FRAMEWORK)
	# The XPC services are only for sandboxed apps.
	rm -rf $(SPARKLE_FRAMEWORK)/XPCServices $(SPARKLE_FRAMEWORK)/Versions/B/XPCServices
	$(SIGN) $(SPARKLE_FRAMEWORK)/Versions/B/Autoupdate
	$(SIGN) $(SPARKLE_FRAMEWORK)/Versions/B/Updater.app
	$(SIGN) $(SPARKLE_FRAMEWORK)
	ditto $(SENTRY)/Sentry.framework $(SENTRY_FRAMEWORK)
	# The headers and the Swift module are only for building against it.
	rm -rf $(SENTRY_FRAMEWORK)/Headers $(SENTRY_FRAMEWORK)/PrivateHeaders $(SENTRY_FRAMEWORK)/Modules \
		$(SENTRY_FRAMEWORK)/Versions/A/Headers $(SENTRY_FRAMEWORK)/Versions/A/PrivateHeaders $(SENTRY_FRAMEWORK)/Versions/A/Modules
	$(SIGN) $(SENTRY_FRAMEWORK)
	cp $(BUILD)/obj/$(HELPER) $@/Contents/Helpers/
	cp $(BUILD)/obj/muskey-cli $@/Contents/Helpers/muskey
	$(SIGN) --identifier com.lowtechguys.Muskey.cli $@/Contents/Helpers/muskey
	$(SIGN) --identifier com.apple.controlcenter.Muskey $@/Contents/Helpers/$(HELPER)
	mkdir -p "$(PLAYER_APP)/Contents/MacOS" "$(PLAYER_APP)/Contents/Resources"
	cp $(BUILD)/obj/player "$(PLAYER_APP)/Contents/MacOS/$(PLAYER)"
	sed "s/1\.0\.1/$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)/" Player/Info.plist > "$(PLAYER_APP)/Contents/Info.plist"
	cp $(BUILD)/obj/Assets.car $(BUILD)/obj/muskey.icns "$(PLAYER_APP)/Contents/Resources/"
	$(SIGN) "$(PLAYER_APP)"
	# Apple Events set the time in players that ignore the seeks from Now Playing, which the hardened runtime allows
	# only with this entitlement.
	$(SIGN) --entitlements Muskey.entitlements $@

install: $(BUNDLE)
	@# Only the Mac app: iPhone simulator apps have the same process name, but their bundles have no Contents/MacOS.
	pkill -f '\.app/Contents/MacOS/$(APP)$$' || true
	@# open would only bring forward a copy that is still quitting, and then nothing runs.
	@for i in $$(seq 1 100); do pgrep -f '\.app/Contents/MacOS/$(APP)$$' >/dev/null || break; sleep 0.1; done
	rm -rf "$(INSTALL_DIR)/$(APP).app"
	ditto $(BUNDLE) "$(INSTALL_DIR)/$(APP).app"
	open "$(INSTALL_DIR)/$(APP).app"

clean:
	rm -rf $(BUILD)

# Release

RELEASE_CSS_URL := https://files.lowtechguys.com/release.css
RELEASE_CSS = $(RELEASE_CSS_URL)?v=$(shell curl -fsS $(RELEASE_CSS_URL) | md5 -q | cut -c1-8)
GENERATE_APPCAST := $(SPARKLE)/bin/generate_appcast
# The update signing key comes from 1Password on stdin, so generate_appcast never waits on a keychain prompt.
SPARKLE_KEY ?= Scripts/op-env.sh op read -n "op://Agent/Sparkle ed25519 update key/credential"
APPCAST_FLAGS := --ed-key-file - --maximum-versions 10 --link "https://lowtechguys.com/muskey" \
	--full-release-notes-url "https://files.lowtechguys.com/muskey/changelog.html" \
	--release-notes-url-prefix https://files.lowtechguys.com/ReleaseNotes/ \
	--download-url-prefix "https://files.lowtechguys.com/releases/"
UPLOAD_SSH := ssh -o ControlMaster=no -o ControlPath=none -o ConnectTimeout=15 -o ServerAliveInterval=15 -o ServerAliveCountMax=4
UPLOAD_RSYNC := rsync -a --partial-dir=.rsync-partial -e "$(UPLOAD_SSH)"

setversion:
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(FULL_VERSION)" -c "Set :CFBundleVersion $(FULL_VERSION)" Info.plist

# The release targets run on the author's Mac: make-app notarizes and staples the app, then makes, notarizes and staples the DMG.
build: SHELL := fish
build: setversion
	rm -rf $(BUILD)
	$(MAKE) $(BUNDLE) TIMESTAMP=--timestamp DEV=
	# The dSYMs that `make sentry` uploads. Only this target writes them, so a build for testing made before the
	# upload never swaps them for dSYMs that don't match the released app.
	mkdir -p $(DSYM_DIR)
	ditto $(APP_DSYM) $(DSYM_DIR)/$(APP).app.dSYM
	ditto $(SENTRY)/dSYMs/Sentry.framework.dSYM $(DSYM_DIR)/Sentry.framework.dSYM
	rm -rf /tmp/apps/$(APP).app
	mkdir -p /tmp/apps Releases
	ditto $(BUNDLE) /tmp/apps/$(APP).app
	make-app --dmg --version $(FULL_VERSION) /tmp/apps/$(APP).app
	cp /tmp/apps/$(APP)-$(FULL_VERSION).dmg Releases/

CHANGELOG.md: $(wildcard ReleaseNotes/*.md)
	tail -n +1 $$(ls ReleaseNotes/*.md | egrep '/[0-9]+(\.[0-9]+)*\.md$$' | sort -Vr) \
		| sed -E 's|==> ReleaseNotes/(.+)\.md <==|# \1\n\n**[Download $(APP) \1 →](https://files.lowtechguys.com/releases/$(APP)-\1.dmg)**|' > $@

Releases/changelog.html: CHANGELOG.md
	pandoc -f gfm --section-divs -o $@ --standalone --metadata title="$(APP) Changelog" --css "$(RELEASE_CSS)" $<

# INCLUDE_RELEASES=1.1.0 (or 1.1.0/1.0.1) adds the notes of those versions under the new ones, for a small update.
INCLUDE_RELEASES=

Releases/$(APP)-%.html: ReleaseNotes/$(VERSION).md
	{ cat $<; for v in $(subst /, ,$(INCLUDE_RELEASES)); do echo; echo "## From v$$v"; echo; cat "ReleaseNotes/$$v.md"; done; } \
		| pandoc -f gfm --section-divs -o $@ --standalone --metadata title="$(APP) $(FULL_VERSION) - Release Notes" --css "$(RELEASE_CSS)"

appcast: Releases/$(APP)-$(FULL_VERSION).html Releases/changelog.html | $(SPARKLE)
	rm -f Releases/$(APP).dmg Releases/$(APP)$(FULL_VERSION)*.delta
ifneq (, $(BETA))
	$(SPARKLE_KEY) | $(GENERATE_APPCAST) $(APPCAST_FLAGS) --channel beta --maximum-deltas 0 -o Releases/appcast.xml Releases
else
	rm -f Releases/$(APP)-*b*.dmg Releases/$(APP)*b*.delta
	$(SPARKLE_KEY) | $(GENERATE_APPCAST) $(APPCAST_FLAGS) --maximum-deltas $(DELTAS) -o Releases/appcast.xml Releases
	cp Releases/$(APP)-$(FULL_VERSION).dmg Releases/$(APP).dmg
endif

# The appcast goes up last, so it never points at a file that isn't there yet.
upload:
	$(UPLOAD_RSYNC) --progress $(filter-out Releases/$(APP).dmg,$(wildcard Releases/*.dmg)) $(wildcard Releases/*.delta) hetzner:/static/lowtechguys/releases/
	$(UPLOAD_RSYNC) -vz Releases/$(APP)-*.html hetzner:/static/lowtechguys/ReleaseNotes/
ifeq (, $(BETA))
	$(UPLOAD_SSH) hetzner 'cd /static/lowtechguys/releases && ln -f $(APP)-$(VERSION).dmg .$(APP).dmg && mv -f .$(APP).dmg $(APP).dmg'
endif
	$(UPLOAD_RSYNC) -vz Releases/appcast.xml Releases/changelog.html hetzner:/static/lowtechguys/muskey/
	cfcli -d lowtechguys.com purge
ifeq (, $(BETA))
	$(MAKE) sentry
endif

release:
	gh release create v$(VERSION) -F ReleaseNotes/$(VERSION).md "Releases/$(APP)-$(VERSION).dmg#$(APP).dmg"
	git fetch --tags

# Sentry

# The organization's ID, the number after the `o` in the DSN, which sentry-cli and the API take as well as its name.
SENTRY_ORG := 84592
SENTRY_PROJECT := muskey
DSYM_DIR := $(BUILD)/dSYMs
DSYM_UUID_FILE := Releases/dsym-uuids.txt
DSYM_OUT := /tmp/dsyms

# Uploads the dSYMs of the last `make build`, so that Sentry can name the functions in the reports of that release.
# The upload needs the classic `sentry-cli`, because the newer `sentry` has no upload for Apple debug files. The token
# comes from ~/.sentryclirc, and an ambient SENTRY_AUTH_TOKEN is removed so that a stale one can't replace it.
sentry:
	env -u SENTRY_AUTH_TOKEN sentry-cli upload-dif --include-sources -o $(SENTRY_ORG) -p $(SENTRY_PROJECT) --wait -- $(DSYM_DIR)
	$(MAKE) record-dsyms

# Sentry keeps dSYMs by their debug ID (the UUID of the binary), not by version. This file maps each version to the
# debug IDs of its dSYMs, which is how `make download-dsym VERSION=x.y.z` finds them later.
record-dsyms:
	@mkdir -p Releases
	@uuids=$$(find "$(DSYM_DIR)" -name '*.dSYM' -exec dwarfdump --uuid {} + 2>/dev/null | awk '{print tolower($$2)}' | sort -u | tr '\n' ' ' | sed 's/  *$$//'); \
	if [ -z "$$uuids" ]; then echo "record-dsyms: no dSYMs found under $(DSYM_DIR)"; exit 0; fi; \
	touch $(DSYM_UUID_FILE); \
	grep -v "^$(FULL_VERSION) =" $(DSYM_UUID_FILE) > $(DSYM_UUID_FILE).tmp 2>/dev/null || true; \
	echo "$(FULL_VERSION) = $$uuids" >> $(DSYM_UUID_FILE).tmp; \
	sort -Vr $(DSYM_UUID_FILE).tmp -o $(DSYM_UUID_FILE); rm -f $(DSYM_UUID_FILE).tmp; \
	echo "record-dsyms: $(FULL_VERSION) -> $$uuids"

# Downloads the dSYMs of a released version from Sentry into $(DSYM_OUT), to symbolicate a crash report by hand:
#   make download-dsym VERSION=x.y.z
download-dsym:
	@test -n "$(VERSION)" || { echo "Usage: make download-dsym VERSION=x.y.z"; exit 1; }
	@test -f $(DSYM_UUID_FILE) || { echo "No $(DSYM_UUID_FILE) yet; run 'make sentry' after a release build to record the UUIDs"; exit 1; }
	@uuids=$$(awk -F' *= *' '$$1=="$(VERSION)"{print $$2}' $(DSYM_UUID_FILE)); \
	if [ -z "$$uuids" ]; then echo "No dSYM UUIDs recorded for $(VERSION). Recorded versions:"; cut -d= -f1 $(DSYM_UUID_FILE) | sed 's/  *$$//; s/^/  /'; exit 1; fi; \
	token=$$(sed -n 's/^ *token *= *//p' ~/.sentryclirc 2>/dev/null | head -1); \
	[ -n "$$token" ] || token=$$SENTRY_AUTH_TOKEN; \
	if [ -z "$$token" ]; then echo "No Sentry auth token found (~/.sentryclirc or \$$SENTRY_AUTH_TOKEN)"; exit 1; fi; \
	out=$(DSYM_OUT)/$(SENTRY_PROJECT)-$(VERSION); mkdir -p "$$out"; \
	api=https://sentry.io/api/0/projects/$(SENTRY_ORG)/$(SENTRY_PROJECT)/files/dsyms; \
	for u in $$uuids; do \
	  curl -fsSL -H "Authorization: Bearer $$token" "$$api/?debug_id=$$u" \
	    | python3 -c 'import json,sys; [print(o["id"], o["objectName"], o["cpuName"], (o.get("data") or {}).get("type","dbg")) for o in json.load(sys.stdin)]' \
	    | while read id obj cpu typ; do \
	        ext=debug; [ "$$typ" = src ] && ext=zip; \
	        echo "  $$obj ($$cpu, $$typ) [$$u] -> id $$id"; \
	        curl -fsSL -H "Authorization: Bearer $$token" "$$api/?id=$$id" -o "$$out/$$obj-$$cpu-$$typ-$$id.$$ext"; \
	      done; \
	done; \
	echo "Downloaded dSYMs for $(VERSION) to $$out"

.PHONY: all install clean setversion build appcast upload release sentry record-dsyms download-dsym stems-model winds-model dettato-model aligner-model trash-test sync-test

# The Core ML models behind the stems. Each prints the size and the SHA-256 of its zip, which go into ModelDownload.
# stems-model: BS-Roformer-SW, from its checkpoint and YAML config.
# winds-model: the woodwind and brass heads of MVSep's 53-stem BS-RoFormer, which find the winds in the song and play as one Winds stem.
# torch 2.7.1 and coremltools 9.0 have no wheels for the newest Python, so the venvs are made with this one.
MODEL_PYTHON ?= python3.12
STEMS_VENV := $(BUILD)/stems-venv
$(STEMS_VENV)/bin/python:
	$(MODEL_PYTHON) -m venv $(STEMS_VENV) && $(STEMS_VENV)/bin/pip install -q torch==2.7.1 coremltools==9.0 pyyaml numpy
stems-model: $(STEMS_VENV)/bin/python
	@test -n "$(CKPT)" -a -n "$(YAML)" || (echo "usage: make stems-model CKPT=BS-Roformer-SW.ckpt YAML=BS-Roformer-SW.yaml" && exit 1)
	cd Scripts/stems-model && $(STEMS_VENV)/bin/python convert.py "$(abspath $(CKPT))" "$(abspath $(YAML))" $(BUILD)/stems-model BSRoformerSW
winds-model: $(STEMS_VENV)/bin/python
	@test -n "$(CKPT)" -a -n "$(YAML)" || (echo "usage: make winds-model CKPT=mvsep_mega_model_bs_roformer_53_stems_v1.ckpt YAML=mvsep_mega_model_bs_roformer_53_stems.yaml" && exit 1)
	cd Scripts/stems-model && $(STEMS_VENV)/bin/python convert.py "$(abspath $(CKPT))" "$(abspath $(YAML))" $(BUILD)/stems-model BSRoformerWinds woodwind,brass

# dettato-model: Dettato's transcriber, which turns a stem into notes, cut at its GRUs into four Core ML models. AUDIO is
# a 16 kHz mono WAV of a song, which the conversion is checked on. Upload the zip as Dettato-<commit>.zip.
DETTATO_COMMIT := 9b724251794f2bbd5eaa43e54734e5a251829130
DETTATO_VENV := $(BUILD)/dettato-venv
$(DETTATO_VENV)/bin/python:
	$(MODEL_PYTHON) -m venv $(DETTATO_VENV) && $(DETTATO_VENV)/bin/pip install -q torch==2.7.1 coremltools==9.0 numpy==2.1.3 \
		"dettato @ git+https://github.com/kobimusic/dettato.git@$(DETTATO_COMMIT)"
dettato-model: $(DETTATO_VENV)/bin/python
	@test -n "$(AUDIO)" || (echo "usage: make dettato-model AUDIO=song-16k.wav" && exit 1)
	$(DETTATO_VENV)/bin/python Scripts/dettato-model/convert.py "$(abspath $(AUDIO))" $(BUILD)/dettato-model


# aligner-model: the speech model that reads sung words for timing lyrics, the second version of Meta's omniASR CTC
# model of 300 million weights. AUDIO is a 16 kHz mono WAV of sung vocals, at least 30 seconds long, which the
# conversion is checked on. The zip is named the way it is hosted, Aligner-omniASR-CTC-300M-v2.zip, next to the first
# version's Aligner-omniASR-CTC-300M.zip, which earlier versions of Muskey download. fairseq2 pins its own torch, so
# this venv doesn't share the others'.
# omnilingual-asr 0.2.0 declares Python 3.12.0 at most, which pip reads as leaving out every later 3.12 release, and
# asks for pyarrow 20 or newer, which this venv keeps below. pip can't resolve both in one call, so pyarrow comes second.
ALIGNER_VENV := $(BUILD)/aligner-venv
$(ALIGNER_VENV)/bin/python:
	$(MODEL_PYTHON) -m venv $(ALIGNER_VENV) && $(ALIGNER_VENV)/bin/pip install -q --ignore-requires-python omnilingual-asr==0.2.0 \
		torch==2.8.0 torchaudio==2.8.0 coremltools==9.0 soundfile && $(ALIGNER_VENV)/bin/pip install -q "pyarrow<20"
aligner-model: $(ALIGNER_VENV)/bin/python
	@test -n "$(AUDIO)" || (echo "usage: make aligner-model AUDIO=vocals-16k.wav" && exit 1)
	$(ALIGNER_VENV)/bin/python Scripts/aligner-model/convert.py "$(abspath $(AUDIO))" $(BUILD)/aligner-model

# Checks the moves to the Trash that the iPhone app asks for, on folders made in a temporary folder.
trash-test:
	mkdir -p $(BUILD)
	swiftc -O -target $(TARGET) Sources/WebTrash.swift Scripts/webtrash-tests/main.swift -o $(BUILD)/webtrash-tests
	$(BUILD)/webtrash-tests

# Checks the Mac's side of the folder sync with the iPhone app on temporary folders.
sync-test:
	mkdir -p $(BUILD)
	swiftc -O -target $(TARGET) Shared/Logging.swift Sources/ContentHash.swift Sources/WebSync.swift Scripts/websync-tests/main.swift -o $(BUILD)/websync-tests
	$(BUILD)/websync-tests
