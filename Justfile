# Build, test and check recipes
scheme := "TilingBud"
dest := "platform=macOS"
result := "build/TestResults.xcresult"

default:
    @just --list

# Once per clone: run the checks of .githooks before every commit
setup:
    git config core.hooksPath .githooks

# Build the app (Debug)
build:
    xcodebuild -scheme {{scheme}} -configuration Debug build

# Build, then add the interface texts the compiler found to the string catalog and mark removed ones stale
# (what Xcode does on build in the IDE)
strings: build
    #!/usr/bin/env bash
    set -euo pipefail
    objects=$(xcodebuild -scheme {{scheme}} -configuration Debug -showBuildSettings 2>/dev/null | awk -F' = ' '/ OBJECT_FILE_DIR_normal /{print $2; exit}')
    xcrun xcstringstool sync TilingBud/Localizable.xcstrings --stringsdata $(find "$objects" -name '*.stringsdata')

# Unit tests with code coverage; live tests stay off (they need opt-in variables)
scan:
    rm -rf {{result}}
    xcodebuild test -scheme {{scheme}} -destination '{{dest}}' -testLanguage en -only-testing:TilingBudTests \
        -enableCodeCoverage YES -resultBundlePath {{result}}
    @just report

# Coverage per file from the last scan
report:
    xcrun xccov view --report --files-for-target TilingBud.app {{result}}

# Static analysis of the app target
analyze:
    xcodebuild analyze -scheme {{scheme}} -destination '{{dest}}' -configuration Debug

# Run the app (quits a running copy first)
run: build
    -pkill -x TilingBud
    for i in $(seq 50); do pgrep -x TilingBud >/dev/null || break; sleep 0.1; done; pkill -9 -x TilingBud || true
    open ~/Library/Developer/Xcode/DerivedData/TilingBud-*/Build/Products/Debug/TilingBud.app

# Code that depends on measured macOS behavior (`// macos-behavior: <id>`), and ids missing from the matrix; fails on a
# missing id
behaviors:
    #!/usr/bin/env bash
    doc=docs/macos-compatibility.md
    status=0
    while IFS=: read -r file line id; do
        grep -q "\`$id\`" "$doc" && state=ok || { state="MISSING in docs/macos-compatibility.md"; status=1; }
        printf '%-32s %-60s %s\n' "$id" "$file:$line" "$state"
    done < <(grep -rno 'macos-behavior: [a-z0-9-]*' TilingBud | sed 's/macos-behavior: //' | sort -t: -k3)
    exit $status

# Private API stays in its place: runtime lookups only in a …PrivateAPI type, SkyLightAPI or MachOSymbols (and the
# deprecated AuthorizationExecuteWithPrivileges in AdministratorSteps), and every looked-up name has a row in the
# "Private and undocumented API" tables of docs/macos-compatibility.md
private-api:
    #!/usr/bin/env bash
    doc=docs/macos-compatibility.md
    allowed='(PrivateAPI|SkyLight|MachOSymbols|AdministratorSteps)\.swift:'
    status=0
    outside=$(grep -rnE '\b(dlsym|dlopen|NSClassFromString|NSSelectorFromString|method_setImplementation|class_replaceMethod|object_setClass)\(' TilingBud | grep -vE "$allowed")
    if [ -n "$outside" ]; then echo "runtime lookup outside a …PrivateAPI type:"; echo "$outside"; status=1; fi
    names=$( { grep -rhoE '"(SLS|CGS|_SLPS|SLPS|_AX|__ZL|GetProcessForPID)[A-Za-z0-9_]*"' TilingBud/Managers/Native/SkyLight.swift
               grep -rhoE '(dlsym\([^"]*|NSClassFromString\(|NSSelectorFromString\()"[^"]+"' TilingBud | grep -oE '"[^"]+"$'
               grep -rhoE 'static let [A-Za-z]+(Class|Symbol|Selector) = "[^"]+"' TilingBud | grep -oE '"[^"]+"$'
             } | tr -d '"' | grep -vxE 'alloc|objc_msgSend' | sort -u)
    for name in $names; do
        grep -q "\`$name\`" "$doc" && state=ok || { state="MISSING in docs/macos-compatibility.md"; status=1; }
        printf '%-60s %s\n' "$name" "$state"
    done
    exit $status

# What a release build costs: builds Release signed like Debug (so the Accessibility grant
# applies), quits the running copy, measures five scenarios with a configuration of the test's own and restarts the
# debug build; report in /tmp/tilingbud_resources.txt, budgets in docs/resource-use.md. About seven minutes.
# Signs with the Apple Development certificate of team TILINGBUD_TEAM (default VLDT6VS7G4)
resources:
    xcodebuild -scheme {{scheme}} -configuration Release -derivedDataPath build/resources.noindex \
        CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="${TILINGBUD_TEAM:-VLDT6VS7G4}" CODE_SIGN_STYLE=Manual build
    -pkill -x TilingBud
    for i in $(seq 50); do pgrep -x TilingBud >/dev/null || break; sleep 0.1; done; pkill -9 -x TilingBud || true
    rm -f /tmp/tilingbud_resources.txt
    open -n -a "Activity Monitor"
    sleep 2
    -TEST_RUNNER_TILINGBUD_LIVE_RESOURCES=1 \
        TEST_RUNNER_TILINGBUD_RESOURCES_APP="$PWD/build/resources.noindex/Build/Products/Release/TilingBud.app" \
        xcodebuild test -scheme {{scheme}} -destination '{{dest}}' -testLanguage en \
        -only-testing:TilingBudTests/LiveResourceTests
    -pkill -n -x "Activity Monitor"
    open ~/Library/Developer/Xcode/DerivedData/TilingBud-*/Build/Products/Debug/TilingBud.app
    cat /tmp/tilingbud_resources.txt || echo "no report: the measurement did not finish, see the test output above"

# Every live test variable (`TILINGBUD_LIVE_*`) in the tests, and variables missing from the "Live tests" table of
# docs/macos-compatibility.md; every "Ruled out" and "Leads" row has a probe (or "manual") and every probe a row; every
# name the probes look up has a row in "Private and undocumented API"
live-tests:
    #!/usr/bin/env bash
    doc=docs/macos-compatibility.md
    status=0
    variables=$(grep -rhoE 'TILINGBUD_LIVE_[A-Z0-9_]+' TilingBudTests | grep -v '_$' | sort -u)
    for name in $variables; do
        grep -q "^| \`$name\` |" "$doc" && state=ok || { state="MISSING in docs/macos-compatibility.md"; status=1; }
        printf '%-40s %s\n' "$name" "$state"
    done
    run=$(grep -oE '^        "[A-Z0-9_]+\|' "{{justfile()}}" | tr -d ' "|' | sort)
    marked=$(grep -E '^\| `TILINGBUD_LIVE_[A-Z0-9_]+` \|.*\| yes' "$doc" | grep -oE 'TILINGBUD_LIVE_[A-Z0-9_]+' | sed 's/TILINGBUD_LIVE_//' | sort)
    if [ "$run" != "$marked" ]; then
        echo "\"yes\" rows in docs/macos-compatibility.md and the entries of just live differ:"
        diff <(echo "$marked") <(echo "$run")
        status=1
    fi
    verdicts=$(awk '/^## Ruled out/{inside=1; next} /^## Diagnostic codes/{inside=0} inside && /^\| / && !/^\| (Feature|Path) \|/ && !/^\|---/' "$doc")
    while IFS= read -r row; do
        [ -n "$row" ] || continue
        probe=$(echo "$row" | awk -F' [|] ' '{ print $NF }' | sed 's/ |$//; s/`//g')
        entry=$(echo "$row" | awk -F' [|] ' '{ print $1 }' | sed 's/^| //')
        case "$probe" in
            manual:*) ;;
            TILINGBUD_LIVE_PROBE_*) echo "$variables" | grep -qx "$probe" || { echo "\"$entry\": probe $probe not in the tests"; status=1; } ;;
            *) echo "\"$entry\": no probe and not manual"; status=1 ;;
        esac
    done <<< "$verdicts"
    for name in $(echo "$variables" | grep '^TILINGBUD_LIVE_PROBE_'); do
        echo "$verdicts" | grep -q "\`$name\`" || { echo "$name: no row in \"Ruled out\" or \"Leads\""; status=1; }
    done
    private_api=$(awk '/^## Private and undocumented API/{inside=1} /^## Behaviors marked in code/{inside=0} inside' "$doc")
    for name in $(grep -oE '"(SLS[A-Za-z]+|[a-z][A-Za-z]*:([A-Za-z]+:)*)"' TilingBudTests/RuledOutProbes.swift | tr -d '"' | sort -u); do
        echo "$private_api" | grep -q "\`$name\`" || { echo "$name: looked up by the probes, no row in \"Private and undocumented API\""; status=1; }
    done
    exit $status

# The check after every macOS update and before a release: runs the live tests marked "yes" in the "Live tests" table
# of docs/macos-compatibility.md one after another on the real desktop (switches spaces, opens and moves windows) and
# writes one report to /tmp/tilingbud_live.txt. Pass names (e.g. `just live AX FOCUS`) to run only those.
live *names: live-tests
    #!/usr/bin/env bash
    set -uo pipefail
    # name | tests (-only-testing, comma-separated) | variables | apps started from the shell first | reports
    entries=(
        "SWITCH|SpaceSwitchLiveTests|SWITCH=1||switch_live"
        "KEYBOARD_SWITCH|LiveKeyboardSwitchTests|KEYBOARD_SWITCH=1||keyboard_switch"
        "SWIPE_SPEED|LiveSwipeSpeedProbe/testHowLongTheSyntheticSwipeSlides|SWIPE_SPEED=1|Activity Monitor|swipe_speed"
        "SWIPE_JUMPS|LiveSwipeSpeedProbe/testSwipeJumpsAcrossSpacesAndDisplays|SWIPE_JUMPS=1||swipe_jumps"
        "FOCUS|LiveFocusTests|FOCUS=1|Activity Monitor,Font Book|focus_live"
        "AX|AXWindowAccessTests/testLiveLookupOfWindowsOnCurrentAndOtherSpaces,WindowTitleTests/testLiveAccessibilityTitlesForCurrentSpaceWindows|AX=1|Activity Monitor|ax_lookup ax_titles"
        "TILE|LiveTilingTests|TILE=1 TILE_PRELAUNCHED=1|Activity Monitor,Font Book|tile_live"
        "MOVE|WindowMoveLiveTests|MOVE=1|Activity Monitor|move_live move_electron_live move_app_live"
        "DIVIDER|LiveDividerDragTests|DIVIDER=1|Activity Monitor,Activity Monitor|divider_live"
        "SPACE_EDIT|LiveSpaceEditTests/testLiveCreateAndDestroyASpace|SPACE_EDIT=1||space_edit_live"
        "VIRTUAL|LiveVirtualSpacesTests|VIRTUAL=1|Activity Monitor,Font Book|virtual_live virtual_crash_live"
        "VIRTUAL_MEASURE|LiveWorkspaceMeasurements|VIRTUAL_MEASURE=1||virtual_measure"
        "VIRTUAL_WAKE|LiveVirtualSpacesTests/testLiveWorkspacesStayWhenTheMonitorWakes|VIRTUAL_WAKE=1|Activity Monitor|virtual_wake_live"
        "SPACE_TO_DISPLAY|LiveSpaceEditTests/testLiveMoveASpaceToTheOtherDisplayDirectly|SPACE_TO_DISPLAY=1||space_to_display_live"
        "MC|LiveMissionControlProbe/testDumpMissionControlTree,LiveMissionControlProbe/testListActionsOfMissionControlButtons|MC=1||mc_tree mc_actions"
        "OVERLAY|LiveOverlayOrderProbe|OVERLAY=1|Activity Monitor,Font Book|overlay_order"
        "CLI|LiveCommandLineTests|CLI=1|Activity Monitor|cli_live"
        "PROBE_ALWAYS_ON_TOP|RuledOutProbes/testAlwaysOnTopOfAnotherAppsWindow|PROBE_ALWAYS_ON_TOP=1|Activity Monitor|probe_always_on_top"
        "PROBE_INSTANT_SWITCH|RuledOutProbes/testSpaceSwitchWithoutSlide|PROBE_INSTANT_SWITCH=1||probe_instant_switch"
        "PROBE_EMBED_WINDOW|RuledOutProbes/testEmbeddingAnotherAppsWindow|PROBE_EMBED_WINDOW=1|Activity Monitor|probe_embed_window"
        "PROBE_WINDOW_ALL_SPACES|RuledOutProbes/testAddingAnotherAppsWindowToADesktop|PROBE_WINDOW_ALL_SPACES=1|Activity Monitor|probe_window_all_spaces"
        "PROBE_SPACE_CREATE|RuledOutProbes/testCreatingADesktopWithoutMissionControl|PROBE_SPACE_CREATE=1||probe_space_create"
        "PROBE_SPACE_REORDER|RuledOutProbes/testReorderingDesktopsThroughTheBridge|PROBE_SPACE_REORDER=1||probe_space_reorder"
        "PROBE_BRIDGED_SWITCH|RuledOutProbes/testSwitchingSpacesThroughTheBridge|PROBE_BRIDGED_SWITCH=1||probe_bridged_switch"
        "PROBE_SPACE_DESTROY|RuledOutProbes/testRemovingADesktopThroughTheBridge|PROBE_SPACE_DESTROY=1||probe_space_destroy"
        "PROBE_TRANSACTION_MOVE|RuledOutProbes/testMovingAnotherAppsWindowInATransaction|PROBE_TRANSACTION_MOVE=1|Activity Monitor|probe_transaction_move"
        "PROBE_SWALLOWED_SHORTCUT|RuledOutProbes/testAHIDTapSeesAPressASessionTapSwallows|PROBE_SWALLOWED_SHORTCUT=1||probe_swallowed_shortcut"
        "PROBE_UPDATE_FREEZE|RuledOutProbes/testFreezingScreenUpdatesHoldsOtherAppsWindowsBack|PROBE_UPDATE_FREEZE=1|Activity Monitor,Font Book|probe_update_freeze"
        "AX_WINDOW_ID|RuledOutProbes/testWindowIDOfAnAccessibilityElementAsksTheApp|AX_WINDOW_ID=1|Activity Monitor|ax_window_id"
        "WINDOW_EVENTS|RuledOutProbes/testWindowServerEventsOfAnotherAppsWindow|WINDOW_EVENTS=1||window_events"
        "PROBE_RAISE_WITHOUT_FOCUS|RuledOutProbes/testRaiseWithoutFocus|PROBE_RAISE_WITHOUT_FOCUS=1||probe_raise_without_focus"
        "PROBE_LOWER_WINDOW|RuledOutProbes/testLowerWindow|PROBE_LOWER_WINDOW=1||probe_lower_window"
        "FOCUS_WITHOUT_RAISE|RuledOutProbes/testFocusWithoutRaise|FOCUS_WITHOUT_RAISE=1||focus_without_raise"
        "MISSION_CONTROL_MODES|RuledOutProbes/testMissionControlExposeAndShowDesktop|MISSION_CONTROL_MODES=1||mission_control_modes"
        "AX_FULL_SCREEN|RuledOutProbes/testAXFullScreen|AX_FULL_SCREEN=1||ax_full_screen"
    )
    selected=" {{names}} "
    report=/tmp/tilingbud_live.txt
    log=$(mktemp -t tilingbud_live)
    {
        vm=$([ "$(sysctl -n kern.hv_vmm_present 2>/dev/null)" = 1 ] && echo ", virtual machine")
        echo "macOS $(sw_vers -productVersion) ($(sysctl -n kern.osversion)), $(csrutil status)$vm"
        echo "just live, $(date '+%Y-%m-%d %H:%M')"
    } > "$report"

    # TILINGBUD_PREBUILT: the derived data of a build for testing made elsewhere (a machine without the signing
    # certificate runs it as it is)
    derived=()
    if [ -n "${TILINGBUD_PREBUILT:-}" ]; then
        derived=(-derivedDataPath "$TILINGBUD_PREBUILT")
        products="$TILINGBUD_PREBUILT/Build/Products"
    elif xcodebuild build-for-testing -scheme {{scheme}} -destination '{{dest}}' > "$log" 2>&1; then
        products=$(ls -d ~/Library/Developer/Xcode/DerivedData/TilingBud-*/Build/Products | head -1)
    else
        echo "build for testing failed, see $log" | tee -a "$report"
        exit 1
    fi

    # A running TilingBud arranges the test windows too (its layout and the test's fight over them): it is quit for
    # every test but CLI, which talks to it, and DIVIDER, which drags between the windows it arranges; it is started
    # again at the end if it ran before
    tilingbud_app="$products/Debug/TilingBud.app"
    was_running=$(pgrep -x TilingBud)

    for entry in "${entries[@]}"; do
        IFS='|' read -r name tests variables apps reports <<< "$entry"
        [ "$selected" = "  " ] || [[ "$selected" == *" $name "* ]] || continue
        # TILINGBUD_LIVE_SKIP: names to leave out of a full run
        [[ " ${TILINGBUD_LIVE_SKIP:-} " == *" $name "* ]] && continue
        echo "== $name" | tee -a "$report"
        if [ "$name" = CLI ] || [ "$name" = DIVIDER ]; then
            pgrep -x TilingBud > /dev/null || { open "$tilingbud_app"; sleep 3; }
        else
            pkill -x TilingBud && sleep 1
        fi

        # The processes the test's apps run in, so exactly those end afterwards (not a copy the user had open)
        IFS=',' read -ra app_list <<< "$apps"
        before=$(for app in "${app_list[@]}"; do pgrep -x "$app"; done)
        for app in "${app_list[@]}"; do open -n -a "$app"; done
        [ -z "$apps" ] || sleep 2
        started=()
        for app in "${app_list[@]}"; do
            for pid in $(pgrep -x "$app"); do grep -qx "$pid" <<< "$before" || started+=("$pid"); done
        done

        only=()
        IFS=',' read -ra test_list <<< "$tests"
        for test in "${test_list[@]}"; do only+=("-only-testing:TilingBudTests/$test"); done
        environment=()
        for variable in $variables; do environment+=("TEST_RUNNER_TILINGBUD_LIVE_$variable"); done
        for file in $reports; do rm -f "/tmp/tilingbud_$file.txt"; done

        env "${environment[@]}" xcodebuild test-without-building -scheme {{scheme}} -destination '{{dest}}' ${derived[@]+"${derived[@]}"} \
            -testLanguage en -parallel-testing-enabled NO "${only[@]}" > "$log" 2>&1
        grep -E "^Test Case '.*' (passed|failed|skipped)" "$log" | sed -E "s/^Test Case '-\[TilingBudTests\.//; s/\]'//" | tee -a "$report"
        grep -E "error: -\[|Test skipped" "$log" | sed -E 's/^.*(error|skipped)/  \1/' | tee -a "$report"
        for file in $reports; do
            [ -f "/tmp/tilingbud_$file.txt" ] && awk '{ print "  " $0 }' "/tmp/tilingbud_$file.txt" >> "$report"
        done

        [ ${#started[@]} -eq 0 ] || { kill "${started[@]}" 2>/dev/null; sleep 1; }
    done
    rm -f "$log"
    if [ -n "$was_running" ] && ! pgrep -x TilingBud > /dev/null; then open "$tilingbud_app"; fi
    echo "report: $report"
