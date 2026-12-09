#!/bin/bash
# Runs the iPhone app's tests in the iOS Simulator: the unit tests, then the smoke set of UI tests, every UI test, or
# the tests named on the command line. Parallel testing spreads the test classes over clones of one simulator, which
# Xcode makes for the run and deletes after it.
#
#   iOS/Scripts/test.sh smoke                  the unit tests but the three slowest, and the smoke set: each
#                                              screen's main paths
#   iOS/Scripts/test.sh full                   the unit tests and every UI test, before a release
#   iOS/Scripts/test.sh unit                   the unit tests only
#   iOS/Scripts/test.sh NAME...                the unit tests and the named tests, where a name is a test method
#                                              (testPlayFromAlbum), a class (SongsQueueTests), Class/testMethod, or a
#                                              whole face (SongsFaceTests, PlayerFaceTests, RecordingTests)
#
# Options:
#   --sim UDID        the simulator that the clones are made from ($MUSKEY_TEST_SIM, or else the first booted iPhone)
#   --workers N       how many clones run tests at once ($MUSKEY_TEST_WORKERS, or 3)
#   --no-unit         leave out the unit tests
#   --no-build        run the last build again
#   --retry           run a failed test up to twice more, and report the ones that passed on a retry as flaky
#   --results PATH    where the result bundle goes (a new folder in /tmp by default)
#   --derived-data P  the build folder ($MUSKEY_DERIVED_DATA, or one in /tmp for this checkout)
#   --list            print the tests that would run, and stop
set -euo pipefail

SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$SELF"; }

IOS="$(cd "$(dirname "$0")/.." && pwd)"
cd "$IOS"

# The smoke set: one or two tests for the main paths of each screen, small enough to run after every change.
SMOKE=(
    LaunchTests/testLaunchesWithMocks
    PlayerRecordTests/testTapOnRecordPausesAndPlays
    PlayerRecordTests/testDoubleTapOnSidesPlaysNextAndPreviousSong
    PlayerRecordTests/testSlideUpOnRecordShowsTracksAndSwipeBringsRecordBack
    PlayerRecordTests/testSongsButtonTurnsThePage
    PlayerLyricsTests/testTapOnLyricsPlaysAndPauses
    PlayerLyricsTests/testPinchOutOnLyricsFillsTheScreen
    PlayerRingTests/testTapOnSlicePicksItsKey
    PlayerDockTests/testHandleOpensAndClosesTheDock
    PlayerDockTests/testTransportButtons
    PlayerInstrumentTests/testTempoStepsSlideAndDoubleTap
    PlayerInstrumentTests/testTapOnInstrumentMutesAndPlays
    SongsPlayTests/testPlayFromAlbum
    SongsSleeveFlowTests/testLongPressOnTheFrontSleeveOpensItsSongs
    SongsSleeveFlowTests/testPlayFromSearch
    SongsQueueTests/testSwipeRightQueues
    SongsHideTests/testSwipeLeftHidesWithUndo
    SongsPageTests/testMiniPlayerTurnsBackToTheRecord
    SongsGlassControlsTests/testGlassControlsOpenBesideTheRecordAndSearch
    SongsOfflineTests/testSongOfAMacThatDoesNotAnswerSaysNotReachable
    SongsLinkTests/testPastedSongLinkShowsItsDetailsAndPlays
    SongsLinkTests/testPastedAlbumIsAddedThroughTheMac
    SongsSettingsTests/testSettingsHasEverySection
    SongsSettingsTests/testPairingWithPastedLink
    RecordingTransportTests/testRecordOpensScreenAndClockRuns
    RecordingTransportTests/testDoneNameSaveListShowsIt
    RecordingListTests/testOverdubCreatesSecondLane
    RecordingSoundKindsTests/testTapTogglesPart
    ShareLinkTests/testSharedSongShowsTheSong
)

# The unit tests that the smoke set leaves out, since each takes a minute or more: the download of a model, a CarPlay
# grid filled to the number of covers that CarPlay allows, and instrument changes on the real audio engine, which plays
# in real time. The full set runs them, and so does a run that names them.
SMOKE_SKIP=(
    MuskeyTests/LyricsTests/testDownloadNotesModelAndTranscribe
    MuskeyTests/CarPlayTests/testAlphabeticalPagesThroughTheAlbums
    MuskeyTests/StemsRestartLiveTests
)

sim="${MUSKEY_TEST_SIM:-}"
workers="${MUSKEY_TEST_WORKERS:-3}"
unit=1
build=1
retry=()
results=""
derived="${MUSKEY_DERIVED_DATA:-/tmp/MuskeyiOSTests-$(printf '%s' "$IOS" | shasum | cut -c1-8)}"
list=0
names=()
while [ $# -gt 0 ]; do
    case "$1" in
        --sim) sim="$2"; shift 2 ;;
        --workers) workers="$2"; shift 2 ;;
        --no-unit) unit=0; shift ;;
        --no-build) build=0; shift ;;
        --retry) retry=(-retry-tests-on-failure -test-iterations 3); shift ;;
        --results) results="$2"; shift 2 ;;
        --derived-data) derived="$2"; shift 2 ;;
        --list) list=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "Unknown option $1" >&2; exit 2 ;;
        *) names+=("$1"); shift ;;
    esac
done
[ ${#names[@]} -gt 0 ] || { usage; exit 2; }

if [ -z "$sim" ]; then
    sim=$(xcrun simctl list devices booted -j | /usr/bin/python3 -I -c '
import json, sys
devices = [d for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"].startswith("iPhone") or "iPhone" in d.get("deviceTypeIdentifier", "")]
print(devices[0]["udid"] if devices else "")')
    [ -n "$sim" ] || { echo "No booted iPhone simulator: pass --sim UDID or set MUSKEY_TEST_SIM" >&2; exit 2; }
fi

# The -only-testing arguments, from the names. An unknown name stops the run, since xcodebuild would run nothing for it
# and still report success.
expanded=()
skip_args=()
for name in "${names[@]}"; do
    if [ "$name" = smoke ]; then
        expanded+=("${SMOKE[@]}")
        for test in "${SMOKE_SKIP[@]}"; do skip_args+=("-skip-testing:$test"); done
    else
        expanded+=("$name")
    fi
done
only=$(/usr/bin/python3 -I - "$IOS" "$unit" "${expanded[@]}" <<'EOF'
import re, sys, pathlib

ios, unit, names = pathlib.Path(sys.argv[1]), sys.argv[2] == "1", sys.argv[3:]
targets = {"Tests": "MuskeyTests", "UITests": "MuskeyUITests"}
classes, bases, tests = {}, {}, {}
for folder, target in targets.items():
    for path in sorted((ios / folder).glob("*.swift")):
        current = None
        for line in path.read_text().splitlines():
            if m := re.match(r"\s*(?:@\w+\s+)*(?:final\s+)?class\s+(\w+)\s*:\s*(\w+)", line):
                current = m.group(1)
                classes[current] = target
                bases.setdefault(m.group(2), []).append(current)
            elif current and (m := re.match(r"\s*func\s+(test\w*)\s*\(", line)):
                tests.setdefault(m.group(1), []).append(current)

def subclasses(base):
    found = []
    for name in bases.get(base, []):
        found += [name] + subclasses(name)
    return found

def family(name):
    """The classes of a base class, or of the name that a whole face had before its tests were split into classes."""
    return subclasses(name) or subclasses(name.removesuffix("Tests") + "TestCase")

selected, unknown = [], []
if unit:
    selected.append("MuskeyTests")
for name in names:
    if name == "unit":
        continue
    if name == "full":
        selected.append("MuskeyUITests")
    elif name in ("MuskeyTests", "MuskeyUITests"):
        selected.append(name)
    elif "/" in name:
        cls, method = name.split("/", 1)
        if cls in targets.values():
            selected.append(name)
        elif found := [c for c in family(cls) if c in tests.get(method, [])]:
            selected += [f"{classes[c]}/{c}/{method}" for c in found]
        elif cls in classes:
            selected.append(f"{classes[cls]}/{name}")
        else:
            unknown.append(name)
    elif name in tests:
        selected += [f"{classes[c]}/{c}/{name}" for c in tests[name]]
    elif family(name):
        selected += [f"{classes[c]}/{c}" for c in family(name)]
    elif name in classes:
        selected.append(f"{classes[name]}/{name}")
    else:
        unknown.append(name)
if unknown:
    sys.exit("No test or class named " + ", ".join(unknown))
print("\n".join(f"-only-testing:{s}" for s in dict.fromkeys(selected)))
EOF
) || exit 2
only_args=()
while IFS= read -r line; do [ -n "$line" ] && only_args+=("$line"); done <<< "$only"
[ ${#only_args[@]} -gt 0 ] || { echo "Nothing to run" >&2; exit 2; }
if [ "$list" = 1 ]; then
    printf '%s\n' "${only_args[@]#-only-testing:}"
    [ ${#skip_args[@]} -eq 0 ] || printf 'except %s\n' "${skip_args[@]#-skip-testing:}"
    exit 0
fi

if [ "$build" = 1 ]; then
    # The project file isn't in the repository: it is made from project.yml, again only when the spec or the list of
    # files changed.
    xcodegen --use-cache --quiet
    echo "Building for testing in $derived"
    mkdir -p "$derived"
    if ! xcodebuild -project MuskeyiOS.xcodeproj -scheme Muskey -destination "id=$sim" -derivedDataPath "$derived" \
        build-for-testing -quiet > "$derived/build.log" 2>&1; then
        grep -E 'error:|BUILD FAILED' "$derived/build.log" | head -40
        echo "The build failed: $derived/build.log" >&2
        exit 1
    fi
fi
xctestrun=$(ls -t "$derived"/Build/Products/Muskey_*.xctestrun 2>/dev/null | head -1)
[ -n "$xctestrun" ] || { echo "No build in $derived" >&2; exit 1; }

results="${results:-$(mktemp -d /tmp/MuskeyTests.XXXXXX)/Tests.xcresult}"
echo "Running ${#only_args[@]} selections on $workers clones of $sim"
start=$(date +%s)
status=0
xcodebuild test-without-building -xctestrun "$xctestrun" -destination "id=$sim" \
    -parallel-testing-enabled YES -parallel-testing-worker-count "$workers" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 240 \
    ${retry[@]+"${retry[@]}"} -resultBundlePath "$results" "${only_args[@]}" ${skip_args[@]+"${skip_args[@]}"} \
    > "${results%.xcresult}.log" 2>&1 || status=$?

/usr/bin/python3 -I - "$results" "$(( $(date +%s) - start ))" <<'EOF'
import json, os, subprocess, sys

path, seconds = sys.argv[1], int(sys.argv[2])
def get(kind):
    out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", kind, "--path", path], capture_output=True, text=True)
    return json.loads(out.stdout) if out.returncode == 0 and out.stdout else {}

summary = get("summary")
if not summary:
    sys.exit(f"No results in {path}: see the log next to it")
print(f"\n{summary.get('passedTests', 0)} passed, {summary.get('failedTests', 0)} failed, "
      f"{summary.get('skippedTests', 0)} skipped in {seconds // 60} min {seconds % 60} s")

# A test that failed and then passed on a retry shows as passed, with a failed repetition under it. The file and line
# of a failed check are only in the tree of tests, not in the summary.
flaky, failed, places = [], [], {}
def first_place(node):
    where = node.get("sourceLocation")
    if node.get("nodeType") == "Failure Message" and where:
        return f"{os.path.basename(where.get('filePath', ''))}:{where.get('lineNumber')}"
    for child in node.get("children", []) or []:
        if found := first_place(child):
            return found
def walk(node, cls=""):
    if node.get("nodeType") == "Test Suite":
        cls = node.get("name", "")
    if node.get("nodeType") == "Test Case":
        name = f"{cls}/{node.get('name')}"
        runs = [c for c in node.get("children", []) if c.get("nodeType") == "Repetition"]
        if node.get("result") == "Passed" and any(r.get("result") == "Failed" for r in runs):
            flaky.append(name)
        if place := first_place(node):
            places[name] = place
        return
    for child in node.get("children", []) or []:
        walk(child, cls)
for node in get("tests").get("testNodes", []):
    walk(node)
for failure in summary.get("testFailures", []):
    name = failure.get("testIdentifierString", failure.get("testName"))
    place = f" ({places[name]})" if name in places else ""
    failed.append(f"  {name}{place}\n    {failure.get('failureText', '').strip()}")
if failed:
    print("\nFailed:\n" + "\n".join(failed))
if flaky:
    print("\nPassed on a retry:\n" + "\n".join(f"  {name}" for name in flaky))
print(f"\nResults: {path}")
EOF
exit $status
