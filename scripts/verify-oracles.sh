#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

MODE="full"
SANITIZER=""
TRIALS=5
REPORT_PATH="$REPO_ROOT/.build/oracle-report.json"
SCREENSHOTS_DIR="$REPO_ROOT/.build/oracle-screenshots"

usage() {
    cat <<'EOF'
Usage: scripts/verify-oracles.sh [options]

Build Release Galley.app, execute the six v1.0, six v1.1 and eight v1.2 acceptance
oracles, run TSan and ASan gates, capture final review screenshots in Light and Dark,
and emit an auditable JSON report at .build/oracle-report.json. The logs of what runs
in parts are kept next to it, in oracle-logs.

Options:
  --headless-ci            Headless CI mode for runners lacking TCC Accessibility/GUI or bare-metal perf isolation.
                           Leaves out the TSan and ASan gates, which CI runs at the same time with --sanitizer
  --sanitizer <name>       Run only the TSan (thread) or ASan (address) gate
  --trials <N>             Trial sweeps for xctrace-audit.sh in full mode (default: 5)
  --output <path>          Report JSON output path (default: .build/oracle-report.json)
  --screenshots-dir <dir>  Directory for PNG screenshots (default: .build/oracle-screenshots)
  -h, --help               Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --headless-ci)
            MODE="headless_ci"
            shift
            ;;
        --sanitizer)
            SANITIZER="${2:?Missing value for --sanitizer}"
            shift 2
            ;;
        --trials)
            TRIALS="${2:?Missing value for --trials}"
            shift 2
            ;;
        --trials=*)
            TRIALS="${1#*=}"
            shift
            ;;
        --output)
            REPORT_PATH="${2:?Missing value for --output}"
            shift 2
            ;;
        --screenshots-dir)
            SCREENSHOTS_DIR="${2:?Missing value for --screenshots-dir}"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if ! [[ "$TRIALS" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid --trials value '$TRIALS': expected positive integer" >&2
    exit 2
fi

cd "$REPO_ROOT"

SANITIZER_FILTER="FileSystemTests|MovedAndDeletedFileTests|WorktreeTests|WorktreeLinkTests|BackgroundWalkAndSymlinkTreeTests|FileLifecycleTests|SaveTargetTests|SlowSaveTests|SymlinkSaveTests|FindAndFilesTests|DocumentSearchTests"
# Lays out a single paragraph of 50,000 lines, which takes half an hour under TSan on a CI runner.
SANITIZER_SKIP="SlowSaveTests/testASaveWritesTheTextItBeganWith"
TSAN_GATE=(swift test --scratch-path .build/tsan --sanitize=thread --filter "$SANITIZER_FILTER" --skip "$SANITIZER_SKIP")
ASAN_GATE=(swift test --scratch-path .build/asan --sanitize=address --filter "$SANITIZER_FILTER" --skip "$SANITIZER_SKIP")

if [[ -n "$SANITIZER" ]]; then
    case "$SANITIZER" in
        thread) GATE=("${TSAN_GATE[@]}") ;;
        address) GATE=("${ASAN_GATE[@]}") ;;
        *) echo "Invalid --sanitizer value '$SANITIZER': expected thread or address" >&2; exit 2 ;;
    esac
    python3 "$SCRIPT_DIR/generate-corpus.py"
    SANITIZER_LOG="$REPO_ROOT/.build/sanitizer-$SANITIZER.log"
    "$SCRIPT_DIR/run-with-watchdog.sh" -- "${GATE[@]}" 2>&1 | tee "$SANITIZER_LOG"
    if ! grep -q "Test Case '.*' passed" "$SANITIZER_LOG" || grep "Test Case '.*' skipped" "$SANITIZER_LOG"; then
        echo "The $SANITIZER sanitizer gate must run its tests and skip none" >&2
        exit 1
    fi
    exit 0
fi

RUN_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/galley-verify-oracles.XXXXXX")"
RESULTS_DIR="$RUN_TMP_DIR/results"
mkdir -p "$RESULTS_DIR" "$SCREENSHOTS_DIR"

AX_APP_PID=""
cleanup() {
    if [[ -n "$AX_APP_PID" ]] && kill -0 "$AX_APP_PID" 2>/dev/null; then
        kill -TERM "$AX_APP_PID" 2>/dev/null || true
        sleep 0.2
        kill -KILL "$AX_APP_PID" 2>/dev/null || true
        wait "$AX_APP_PID" 2>/dev/null || true
    fi
    rm -rf "$RUN_TMP_DIR"
}
trap cleanup EXIT INT TERM

APP_BIN="./.build/release/Galley.app/Contents/MacOS/GalleyApp"
XCTRACE_JSON="$REPO_ROOT/.build/xctrace-summary.json"
XCTRACE_MD="$REPO_ROOT/.build/xctrace-summary.md"

run_step() {
    local step_id="$1"
    shift
    local out_file="$RESULTS_DIR/${step_id}.log"
    local rc_file="$RESULTS_DIR/${step_id}.rc"
    echo "[verify-oracles] Running $step_id..."
    # The output of a step is only shown once it ends, so a frozen one would leave no trace.
    # The xctrace audit is left out, because it is quiet while it records.
    if [[ "$(type -t "$1")" == file && "$step_id" != xctrace_audit ]]; then
        set -- "$SCRIPT_DIR/run-with-watchdog.sh" --silence 600 -- "$@"
    fi
    set +e
    "$@" > "$out_file" 2>&1
    local rc=$?
    set -e
    printf '%d\n' "$rc" > "$rc_file"
    if [[ "$rc" -ne 0 ]]; then
        echo "[verify-oracles] FAILED $step_id (exit=$rc)" >&2
        if [[ "$rc" -eq 124 ]]; then
            sed -n '/^::group::/,$p' "$out_file" >&2
        else
            # The failed test is often not among the last lines.
            grep -E "error:|Test Case '.*' failed" "$out_file" | head -n 40 >&2 || true
            tail -n 40 "$out_file" >&2 || true
        fi
    else
        echo "[verify-oracles] OK $step_id"
    fi
}

check_galley_core_no_appkit() {
    if grep -rnE '^\s*import\s+(AppKit|Cocoa)\b' Sources/GalleyCore; then
        echo "GalleyCore must not import AppKit or Cocoa" >&2
        return 1
    fi
    local bin_dir
    bin_dir="$(swift build -c release --show-bin-path)"
    local found=0
    while IFS= read -r obj; do
        found=1
        if otool -L "$obj" | grep -iqE 'AppKit|Cocoa'; then
            echo "GalleyCore links AppKit or Cocoa: $obj" >&2
            return 1
        fi
        if otool -l "$obj" | grep -iqE 'AppKit|Cocoa'; then
            echo "GalleyCore references AppKit or Cocoa linker flags: $obj" >&2
            return 1
        fi
    done < <(find "$bin_dir" \( -path '*GalleyCore*.build/*.o' -o -name 'GalleyCore.o' -o -name 'libGalleyCore.a' \))
    if [[ "$found" -ne 1 ]]; then
        echo "No GalleyCore objects found under $bin_dir" >&2
        return 1
    fi
    echo "galley_core_zero_appkit=true"
}

run_live_ax_inspect() {
    local app_log="$RUN_TMP_DIR/ax-app.log"
    "$APP_BIN" \
        --open .build/test-corpus/markdown/showcase_sample.md \
        --mode mono \
        --hold-seconds 20 > "$app_log" 2>&1 &
    AX_APP_PID=$!

    local ready=0
    for _ in $(seq 1 150); do
        if ! kill -0 "$AX_APP_PID" 2>/dev/null; then
            echo "GalleyApp exited prematurely before AX inspection" >&2
            cat "$app_log" >&2 || true
            AX_APP_PID=""
            return 1
        fi
        if grep -q "ready pid=" "$app_log" 2>/dev/null; then
            ready=1
            break
        fi
        sleep 0.1
    done
    if [[ "$ready" -ne 1 ]]; then
        echo "Timed out waiting for GalleyApp ready pid=" >&2
        cat "$app_log" >&2 || true
        kill -TERM "$AX_APP_PID" 2>/dev/null || true
        wait "$AX_APP_PID" 2>/dev/null || true
        AX_APP_PID=""
        return 1
    fi

    local ax_rc=0
    swift "$REPO_ROOT/scripts/ax-inspect.swift" "$AX_APP_PID" --json --assert-clean-prose --timeout 5 || ax_rc=$?

    kill -TERM "$AX_APP_PID" 2>/dev/null || true
    for _ in $(seq 1 30); do
        if ! kill -0 "$AX_APP_PID" 2>/dev/null; then
            break
        fi
        sleep 0.1
    done
    if kill -0 "$AX_APP_PID" 2>/dev/null; then
        kill -KILL "$AX_APP_PID" 2>/dev/null || true
    fi
    wait "$AX_APP_PID" 2>/dev/null || true
    AX_APP_PID=""
    return "$ax_rc"
}

# Every sentence of docs/v1.1/SPEC.md section 3, and what proves it: oracle | sentence | checks.
#   Class/test    the test ran in one of the steps below, and passed every time
#   step:<id>     the step succeeded
#   v1.0          all six v1.0 oracles pass
#   full:<check>  needs a real display and an idle machine, so only full mode runs it.
#                 The sanitizer gates are here because CI runs them in jobs of their own
#   manual:<why>  nothing here proves it
V11_CLAUSES="$RUN_TMP_DIR/v11-clauses.txt"
cat > "$V11_CLAUSES" <<'EOF'
0 | All six v1.0 oracles still pass | v1.0
1 | Badges, shortcut pills, focus and validation text, DP footers, "Unvisited" and the outline keycaps are gone | V11OraclesTests/testOracle1NoScreenShowsLeftoverCopy; ChromeTests/testBreadcrumbBarOmitsEngineBadgeWhilePreservingModeBreadcrumbsAndDirtyDot; ChromeTests/testFloatingOutlineHeaderShowsOnlyOnThisPageWithoutShortcutKeycaps
1 | The Quick Switcher keeps its "0.00 ms · 35k" readout | V11OraclesTests/testOracle1NoScreenShowsLeftoverCopy
1 | Recency labels show on visited rows only | V11OraclesTests/testOracle1NoScreenShowsLeftoverCopy; PanelsTests/testQuickSwitcherCopyCleanupRecencyLabelsAndMatchSummary
1 | The Command Palette footer reads "↑↓ Navigate   ↵ Run   ⎋ Dismiss" | V11OraclesTests/testOracle1NoScreenShowsLeftoverCopy; PanelsTests/testCommandPaletteCopyCleanupLayoutAndFooterCounts
2 | Window chrome, canvas, panels, conflict banner and diff sheet follow a live switch, with no stale layer color | V11OraclesTests/testOracle2SwitchingLiveLooksLikeStartingInThatAppearance; ChromeTests/testTenLiveLightDarkSwitchesRefreshAllLayersAndPreserveTextKit2Invariants; step:v11_appearance_probe
2 | "System" follows a change of the macOS setting while the app runs | manual: the setting belongs to the whole Mac, so no test changes it; switching to System is compared with starting in System
2 | No TextKit 1 fallback and empty renderingAttributes | V11OraclesTests/testOracle2SwitchingLiveLooksLikeStartingInThatAppearance; step:v11_appearance_probe
3 | Lists, tasks, thematic breaks, tables, frontmatter, autolinks and escapes hide and show their marks | V11OraclesTests/testOracle3Tier1MarkdownInTheMiddleOf50000Lines; EditorTests/testTier1UnorderedAndOrderedListsRenderingAndHitTesting; EditorTests/testTier1GFMTaskListsCheckboxesHitTargetsAndLiveToggle; EditorTests/testTier1ThematicBreaksRenderingRevealAndZeroScrollJump; EditorTests/testTier1PipeTablesRenderingInlineConcealmentAndInteractiveRows; EditorTests/testTier1YAMLAndTOMLFrontmatterRenderingAndStrictIsolation; EditorTests/testTier1AutolinksAndBackslashEscapesRenderingAndReveal
3 | No invariant violation and clean Accessibility prose | V11OraclesTests/testOracle3Tier1MarkdownInTheMiddleOf50000Lines; EditorTests/testTier1SymmetricNavigationAccessibilityAdaptiveColorsAndZeroScrollJump; EditorTests/testTier1CombinedFixtureSweepSaveAndGitDiffExitCode
3 | Showing and hiding marks scrolls by 0.00 pt | V11OraclesTests/testOracle3Tier1MarkdownInTheMiddleOf50000Lines; EditorTests/testTier1SymmetricNavigationAccessibilityAdaptiveColorsAndZeroScrollJump
3 | Typing in hostile_50k.md stays within 16.0 ms p99 | full:EditorPerfTests/testHostile50kLine25000TypingPerformance; full:step:xctrace_audit
4 | Cmd+Click and Cmd+Return follow web links, #headings and relative .md links | V11OraclesTests/testOracle4AnEditingSessionLeavesAMinimalGitDiff; LinkAndTaskEditorTests/testCommandClickFollowsOnReleaseAndLeavesTheCaretAlone; LinkNavigationEditorTests/testLinksLandOnTheirFileAndHeading; LinkNavigationEditorTests/testOnlyURLsWithASchemeLeaveGalley
4 | A checkbox click and Cmd+L change one line in git diff | V11OraclesTests/testOracle4AnEditingSessionLeavesAMinimalGitDiff; LinkAndTaskEditorTests/testClickingACheckboxReplacesOneCharacterAndNothingElse; MarkdownEditingEditorTests/testCommandLDoesWhatAClickOnTheCheckboxDoes
4 | Smart Enter, Tab, Shift+Tab and the formatting chords are safe with international input | InputTests/testAll15Spike6InternationalDeadKeyAndCJKIMECasesPassWithZeroStolenKeys; InputTests/testEditingChordsEditTheDocumentAndYieldToTheUsersKeymap; MarkdownEditingEditorTests/testKeysDuringCompositionOnlyCommitIt; MarkdownEditingEditorTests/testKeysTellTheInputMethodThatTheCompositionIsOver; MarkdownEditingEditorTests/testCommandsDuringCompositionDoNothing
4 | The same with a real input method and its candidate window | manual: tests compose through NSTextInputClient, the interface an input method calls; no script can drive the input method itself
4 | Find searches hostile_50k.md within 10 ms p99 | full:DocumentSearchPerfTests/testPlainSearchOf50kLinesStaysWithinBudget
4 | Match highlights leave renderingAttributes empty | V11OraclesTests/testOracle4AnEditingSessionLeavesAMinimalGitDiff; FindEditorTests/testHighlightsLeaveRenderingAttributesEmpty
4 | Replace All is one undo step | V11OraclesTests/testOracle4AnEditingSessionLeavesAMinimalGitDiff; FindEditorTests/testReplaceAllIsOneUndoStepFromTheBarOrTheEditor
5 | Cmd+N opens an untitled document, and Cmd+S offers the open folder | FileLifecycleTests/testNewFileRemembersTheOpenFolder; FileLifecycleTests/testANoteSavedIntoItsFolderJoinsThatWorkspace
5 | Cmd+Shift+S writes atomically and keeps the document's metadata | FileLifecycleTests/testSaveAsKeepsTheBytesAndLeavesTheOldFileAlone; FileLifecycleTests/testSaveAsOverOtherFiles; SaveTargetTests/testAFileThatChangedSinceTheSaveWasAskedForIsKept
5 | Watcher and sidebar move to the new file | FileLifecycleTests/testTheWatcherFollowsTheNewFile; FileLifecycleTests/testSaveAsKeepsTheBytesAndLeavesTheOldFileAlone
5 | Cmd+W asks Save, Don't Save or Cancel, and no answer loses an edit by accident | FileLifecycleTests/testClosingAFileWithUnsavedEdits; FileLifecycleTests/testClosingAnUntitledDocumentAsksWhereToSave; FileLifecycleTests/testAFailedSaveKeepsTheDocumentOpen; FileLifecycleTests/testOnlyDontSaveDiscards; LinkNavigationEditorTests/testTheSheetButtonsDoWhatTheySay
5 | Cmd+Q asks the same for every unsaved document | AppQuitTests/testTheAppAsksBeforeItQuits; FileLifecycleTests/testQuittingAsksAboutEveryUnsavedDocument; FileLifecycleTests/testCancellingAQuitLeavesEveryDocument; FileLifecycleTests/testAFailedSaveStopsTheQuit
6 | The menu and the Command Palette enable the same commands in every focus context | OraclesTests/testOracle6NativeAppKitInputIMEAXAndCommandParity; PanelsTests/test35CoreAndFull150MenuToPaletteParityAcrossAllFocusStates
6 | No TSan race and no ASan error | full:step:sanitizer_tsan; full:step:sanitizer_asan
6 | scripts/xctrace-audit.sh passes | full:step:xctrace_audit
EOF

# The sentences of docs/v1.2/SPEC.md section 3, in the same form. A number such as 1.13 is the section whose "Done when"
# says it, for sentences that belong to no oracle.
V12_CLAUSES="$RUN_TMP_DIR/v12-clauses.txt"
cat > "$V12_CLAUSES" <<'EOF'
0 | Every "Done when" of sections 1.2 to 1.14 passes | manual: CI runs the tests of every section on macos-15 and macos-26. This script runs those that an oracle or section below names
1 | Open, wheel, resize, toggle, Find, reload, relaunch and jump, one after another in each of the three real documents, keep the reader's line within 1 pt | V12OraclesTests/testOracle1TheReaderKeepsTheirLineInTheFirstSpec; V12OraclesTests/testOracle1TheReaderKeepsTheirLineInTheSecondSpec; V12OraclesTests/testOracle1TheReaderKeepsTheirLineInTheReadme
1 | Scrolling with the wheel shows every line of the three real documents once and in order | ScrollAndFreezeRegressionTests/testWheelShowsEveryLineOfTheFirstSpec; ScrollAndFreezeRegressionTests/testWheelShowsEveryLineOfTheSecondSpec; ScrollAndFreezeRegressionTests/testWheelShowsEveryLineOfTheReadme
1 | The same in documents that are too long to be laid out in full | ScrollAndFreezeRegressionTests/testWheelShowsEveryLineOfALongDocumentInTheIDE; ScrollAndFreezeRegressionTests/testWheelShowsEveryLineOfALongDocumentInTheWriter; ScrollAndFreezeRegressionTests/testWheelKeepsUpInADocumentOfManyShortLines
1 | The line stays there too, also while the divider is dragged | ReadingPositionTests/testAnotherWindowWidthKeepsTheLineAtTheTop; ReadingPositionTests/testDraggingTheDividerKeepsTheLineAtTheTop; ReadingPositionTests/testTheOtherViewModeAndBackKeepTheLineAtTheTop; ReloadUndoAndPlaceTests/testLinesAddedAboveLeaveTheTextAlone; JumpAndOutlineTests/testEveryHeadingOfManyLinesLandsAtTheHeightOfTheFirstLine; SessionPersistenceAndPlaceTests/testARelaunchComesBackToTheLineAndTheCaret
1 | No screen is blank | ScrollAndFreezeRegressionTests/testTheTopOfALongDocumentIsNeverBlank; ScrollAndFreezeRegressionTests/testAJumpAboveTheFirstLineIsNeverBlank; ScrollAndFreezeRegressionTests/testTheEndOfALongDocumentIsNeverBlank; ScrollAndFreezeRegressionTests/testNoLineIsMissingAfterTheWindowGetsWider; ScrollAndFreezeRegressionTests/testThePageIsNotEmptyInTheOtherModeOrBackInAWorkspace
2 | The caret and the selection stand evenly around every kind of text | LineMetricsAndSpacingTests/testTheCaretAndTheSelectionStandEvenlyAroundTheText
2 | So do cards and table rows | LineMetricsAndSpacingTests/testACodeBlockHasTheSameRoomOnAllSides; LineMetricsAndSpacingTests/testCardsWhoseFencesAreLinesHaveTheSameRoomAboveAndBelow; LineMetricsAndSpacingTests/testTableRowsHaveTheSameRoomAboveAndBelow
2 | So do Find highlights | V12OraclesTests/testOracle2FindHighlightsStandEvenlyAroundTheText
3 | Every letter in a selection looks selected, in every kind of text, both view modes, Light and Dark, with and without the focus | V12OraclesTests/testOracle3EveryLetterInASelectionLooksSelected; SelectionVisibilityTests/testASelectionShowsInEveryCard; TableSelectionAndNavigationTests/testTheSelectionShowsInFinishedRows; TableSelectionAndNavigationTests/testCodeInAFinishedRowLetsTheSelectionThrough
3 | Copy gives the Markdown between the two ends, hidden marks included | V12OraclesTests/testOracle3CopyGivesTheMarkdownBetweenTheTwoEnds; TableSelectionAndNavigationTests/testCopyGivesTheMarkdownOfTheSelection
4 | No letter is lost in random typing, saves, reloads, crashes and restarts while a second app writes, renames, empties and deletes the files | V12OraclesTests/testOracle4NoLetterIsLostInRandomSessions; full:step:v12_text_sessions
4 | None is lost when the process is killed, and the file is always one whole version | V12OraclesTests/testOracle4NoLetterIsLostWhenTheProcessIsKilled
4 | Text comes back after a crash, and Undo brings back what a reload dropped | CrashRecoveryAndStuckSaveTests/testAFileAndANoteComeBackAndTheFileKeepsItsBytes; CrashRecoveryAndStuckSaveTests/testRecoveredTextOutlivesAnotherCrashAndCanBeSaved; CrashRecoveryAndStuckSaveTests/testTextsForOneFileNeverReplaceEachOther; ReloadUndoAndPlaceTests/testNoTextIsLostInAnyOrderOfEditsReloadsAndSaves; ReloadUndoAndPlaceTests/testUndoBringsBackTheEditsThatAReloadDropped
4 | Unsaved text follows a file that is renamed, and stays when it is deleted | MovedAndDeletedFileTests/testARenameKeepsEditsUndoAndCaret; MovedAndDeletedFileTests/testADeletedFileCountsAsUnsaved; MovedAndDeletedFileTests/testAppsThatSaveThroughABackup
5 | One word changed gives a one-line diff in a linked file with mixed line endings, and the link stays a link | V12OraclesTests/testOracle5OneWordIsAOneLineDiffInALinkedFileWithMixedEndings; ReloadUndoAndPlaceTests/testSavesChangeOnlyTheEditedLinesOfAMixedFile; SymlinkSaveTests/testASaveWritesTheFileAtTheEndOfTheLinks
5 | One word changed gives a one-line diff in a file with a damaged byte, and the byte is still there | DamagedFilesTests/testOneWordIsAOneLineDiffNextToADamagedByte; DamagedFilesTests/testReloadsAndUndoKeepTheBytesOfTheirVersion; DamagedBytesAndEncodingTests/testAWordChangedNextToADamagedByteIsAOneLineDiff
5 | Dates, access rules and second names survive a save, and a file that can't be replaced is written in place or refused with a reason | SaveDurabilityOraclesTests/testOracle5DatesAndAccessRulesSurviveASave; SaveDurabilityOraclesTests/testOracle5BothNamesOfAFileShowTheSavedText; SaveDurabilityOraclesTests/testOracle5AFileInAFolderWithoutWritePermissionCanBeSaved; SaveDurabilityOraclesTests/testOracle5AReadOnlyFileIsRefusedWithAReason
6 | Every child keeps its parent after Tab, Shift+Tab, Return and paste, judged by cmark-gfm | ListStructureOracleTests/testTheTableInTheSpecification; ListStructureOracleTests/testEveryItemKeepsItsPlaceInRandomLists; ListStructureOracleTests/testReturnKeepsEveryItemWithItsParent; ListStructureOracleTests/testPasteKeepsEveryItemWithItsParent
6 | The same in 3,000 random lists | full:step:v12_random_lists
7 | A 64 KB paragraph that is slow to parse never blocks the app for a second, also when it is copied | V11OraclesTests/testA64KBParagraphThatIsSlowToParseNeverBlocksTheApp
7 | It opens as plain text, takes keys and copies | EditorTests/testAParagraphThatIsTooSlowToParseOpensAsPlainTextAndTakesKeys; SyntaxTests/testAParagraphThatIsTooSlowToParseStaysPlainAndIsNotTriedAgain; ClipboardTests/testAParagraphThatIsTooSlowToParseIsCopiedAsPlainText
7 | A named pipe is refused at once, and the open document stays | FileSystemTests/testANamedPipeIsRefusedWithoutWaitingForAWriter; FileSystemTests/testTheEditorRefusesANamedPipeAndKeepsItsText
7 | The six recorded editing sessions that froze Galley have no step over a second | ScrollAndFreezeRegressionTests/testRecordedSessionsNeverFreeze
7 | So do 300 random ones | full:step:v12_random_sessions
7 | A missing file and a missing folder never block the app for a second or leave a blank window | V12OraclesTests/testOracle7AMissingFileAndAMissingFolder; MissingWorkspaceTests/testASlowDiskHoldsUpNothing; MissingWorkspaceTests/testClosingGoesToTheOneUsedLastThatCanBeRead
7 | Neither does a save that never ends | V12OraclesTests/testOracle7ASaveThatNeverEnds; SlowSaveTests/testASaveThatNeverEndsHoldsUpNoOtherDocument; CrashRecoveryAndStuckSaveTests/testQuitAnywayBringsTheTextBack
7 | Neither does a document that ends Galley on open, because the third start opens nothing by itself | V12OraclesTests/testOracle7ADocumentThatEndsGalleyOnOpen; CrashRecoveryAndStuckSaveTests/testTheThirdStartOpensNothingAndKeepsEverything
7 | Neither does a folder with 18 levels of links, which opens in under 0.5 seconds and lists its 20 files once | V12OraclesTests/testOracle7AFolderWith18LevelsOfLinks; WorktreeLinkTests/testEighteenLevelsOfLinksListEveryFileOnce
7 | Neither does a folder with an unreadable one in it, and the rest of it is listed | V12OraclesTests/testOracle7AnUnreadableSubfolder; BackgroundWalkAndSymlinkTreeTests/testAnUnreadableSubfolderDoesNotBlockTheFolder; BackgroundWalkAndSymlinkTreeTests/testAnUnreadableFolderIsNamed
7 | Neither does a program or a 20 MB log, as long as nobody chose Open for the log | V12OraclesTests/testOracle7AProgramAndA20MBLog; BinaryAndLargeFileGuardTests/testEveryWayRefusesAProgramAndKeepsTheDocument; BinaryAndLargeFileGuardTests/testEveryWayAsksBeforeAVeryLargeFileAndCancelKeepsTheDocument
8 | All of this runs before the tag on macos-15 and macos-26, and once on a Mac with the newest macOS | manual: CI runs the whole test suite on both, but this script and the sanitizers on macos-15 only; a full run of this script is the one on the Mac
1.13 | https opens without a question, smb, ssh and shortcuts ask, and Cancel opens nothing | LinkNavigationEditorTests/testLinksToOtherAppsAndDisguisedLinksAskBeforeTheyOpen; LinkNavigationEditorTests/testTheLinkQuestionOnScreen; LinkOpenPolicyTests/testWebAndMailOpenAtOnceAndEverythingElseAsks
1.14 | Every row of a 300 row table, with bold, code and links after the first screen, has the same columns at every scroll position | V12OraclesTests/testSection14EveryRowOfALongTableHasTheSameColumns; TableColumnStabilityTests/testScrollingMovesNoColumn; TableColumnStabilityTests/testOpeningARowMovesNoColumn
1.14 | matrix[i][j] shows every character | LinkDefinitionEditorTests/testBracketsHideAndShowWithTheirDefinition; LinkDefinitionEditorTests/testALinkFarFromItsDefinitionChangesToo
1.14 | Replace All of galley in CHANGELOG.md keeps all 57 links with the default button and changes all 65 matches with the other one, in one undo step | V12OraclesTests/testSection14ReplaceAllInTheChangelog; FindEditorTests/testEachAnswerIsOneUndoStep
EOF

named_tests() {
    grep -oE '(full:)?[A-Za-z0-9]+Tests/test[A-Za-z0-9]+' "$1" | grep -v -e '^full:' -e 'OraclesTests/' | sort -u | paste -sd '|' -
}

LOGS_DIR="$(dirname "$REPORT_PATH")/oracle-logs"

# Runs a test five times at once, each time with another fifth of the seeds, because one part after another takes
# minutes. A run of XCTest that finds no test ends well too, so each part has to report how many tests passed.
#   run_parts <name> <seeds> <range> <variable> <Bundle.Class[/test]> <tests that pass in each part>
# <range> is how the test writes its seeds, `..<` without the last number or `-` with it.
run_parts() {
    local name="$1" count="$2" range="$3" variable="$4" tests="$5" expected="$6"
    local bundle part size last log passed rc=0 good=0
    local pids=()
    bundle="$(swift build -c release --show-bin-path)/${tests%%.*}.xctest" || return 1
    mkdir -p "$LOGS_DIR"
    size=$((count / 5))
    for part in 0 1 2 3 4; do
        last=$(((part + 1) * size))
        if [[ "$range" == "-" ]]; then
            last=$((last - 1))
        fi
        "$SCRIPT_DIR/run-with-watchdog.sh" --silence 600 -- env "$variable=$((part * size))$range$last" \
            xcrun xctest -XCTest "$tests" "$bundle" > "$LOGS_DIR/$name-$part.log" 2>&1 &
        pids+=($!)
    done
    for part in 0 1 2 3 4; do
        log="$LOGS_DIR/$name-$part.log"
        wait "${pids[$part]}" || rc=1
        cat "$log"
        passed="$(grep -c "Test Case '.*' passed" "$log" || true)"
        if [[ "$passed" -eq "$expected" ]] && ! grep -qE "Test Case '.*' (failed|skipped)" "$log"; then
            good=$((good + 1))
        fi
    done
    echo "$name: $good of 5 parts passed"
    [[ "$rc" -eq 0 && "$good" -eq 5 ]]
}

run_step "preflight_corpus" python3 "$REPO_ROOT/scripts/generate-corpus.py"
run_step "preflight_build_release_app" "$REPO_ROOT/scripts/build-app.sh" release
run_step "preflight_codesign" codesign --verify --strict "$REPO_ROOT/.build/release/Galley.app"
run_step "preflight_galleycore_no_appkit" check_galley_core_no_appkit
run_step "unit_oracles_tests" swift test -c release --filter OraclesTests

run_step "oracle1_tests" swift test -c release --filter "CodecLiveTests|SlowSaveTests|FileLifecycleTests|VersionChoiceTests|SharedFileTests|AppQuitTests|OraclesTests/testOracle1LosslessGitEndToEndFlow"
run_step "oracle1_live_probe" "$APP_BIN" --open .build/test-corpus/markdown/showcase_sample.md --live-probe --smoke-exit
run_step "oracle1_chrome_probe" "$APP_BIN" --open .build/test-corpus/git_torture --chrome-live-probe --smoke-exit

run_step "oracle2_tests" swift test -c release --filter "SyntaxLiveTests|OraclesTests/testOracle2IncrementalCSTAndDocumentSymbolsParity"

BENCH_ENV=(GALLEY_BENCH=1)
if [[ "$MODE" == "headless_ci" ]]; then
    BENCH_ENV+=(GALLEY_BENCH_SKIP_LATENCY_GATES=1)
fi

run_step "oracle3_showcase_probe" "$APP_BIN" --open .build/test-corpus/markdown/showcase_sample.md --live-probe --smoke-exit
run_step "oracle3_unicode_probe" "$APP_BIN" --open .build/test-corpus/markdown/hostile_unicode.md --live-probe --smoke-exit
sleep 1
# Opening a long document lays out only what is near the screen, and the wheel shows every line once, in order.
ORACLE3_FILTER="EditorPerfTests|OraclesTests/testOracle3TextKit2ConcealmentScrollJumpAndScoping|ScrollAndFreezeRegressionTests/testWheel"
if [[ "$MODE" == "full" ]]; then
    ORACLE3_FILTER+="|DocumentSearchPerfTests"
fi
run_step "oracle3_perf_and_tests" env "${BENCH_ENV[@]}" swift test -c release --filter "$ORACLE3_FILTER"

run_step "oracle4_tests" swift test -c release --filter "WorktreeLiveTests|FileSystemLiveTests|OraclesTests/testOracle4WorktreeGitIgnoreSymlinksAndConflictBannerFlow"
if [[ "$MODE" == "full" ]]; then
    run_step "sanitizer_tsan" "${TSAN_GATE[@]}"
    run_step "sanitizer_asan" "${ASAN_GATE[@]}"
fi

run_step "oracle5_live_tests" swift test -c release --filter "SearchLiveTests|OraclesTests/testOracle5QuickSwitcherAndWorkspaceSwitchCrossSubsystemFlow"
run_step "oracle5_perf_tests" env "${BENCH_ENV[@]}" swift test -c release --filter "PanelsPerfTests|WorkspacePerfTests"

run_step "oracle6_input_probe" "$APP_BIN" --input-live-probe --smoke-exit
run_step "oracle6_tests" swift test -c release --filter "PanelsTests|OraclesTests/testOracle6NativeAppKitInputIMEAXAndCommandParity"

APPEARANCE_DIR="$SCREENSHOTS_DIR/appearance"
rm -rf "$APPEARANCE_DIR"
run_step "v11_appearance_probe" "$APP_BIN" --appearance-live-probe --appearance-screenshots "$APPEARANCE_DIR" --smoke-exit
run_step "v11_tests" swift test -c release --filter "$(named_tests "$V11_CLAUSES")"
run_step "v12_tests" swift test -c release --filter "$(named_tests "$V12_CLAUSES")"

if [[ "$MODE" == "full" ]]; then
    run_step "v12_random_sessions" run_parts random-sessions 300 "..<" GALLEY_SESSIONS \
        GalleyAppTests.ScrollAndFreezeRegressionTests/testRandomSessionsNeverFreeze 1
    run_step "v12_text_sessions" run_parts text-sessions 60 "..<" GALLEY_TEXT_SESSIONS \
        GalleyAppTests.V12OraclesTests/testOracle4NoLetterIsLostInRandomSessions 1
    run_step "v12_random_lists" run_parts random-lists 3000 "-" GALLEY_LIST_SEEDS \
        GalleyCoreTests.ListStructureOracleTests "$(grep -c '^    func test' Tests/GalleyCoreTests/Editing/ListStructureOracleTests.swift)"
    run_step "xctrace_audit" "$REPO_ROOT/scripts/xctrace-audit.sh" \
        --trials "$TRIALS" \
        --output-json "$XCTRACE_JSON" \
        --output-md "$XCTRACE_MD"
    run_step "oracle6_ax_inspect" run_live_ax_inspect
fi

SHOT_IDE="$SCREENSHOTS_DIR/technical_ide.png"
SHOT_MONO="$SCREENSHOTS_DIR/monospace_writer.png"
SHOT_OUTLINE="$SCREENSHOTS_DIR/floating_outline.png"

run_step "screenshot_technical_ide" "$APP_BIN" \
    --open .build/test-corpus/markdown \
    --open-file showcase_sample.md \
    --mode ide \
    --screenshot "$SHOT_IDE" \
    --smoke-exit

run_step "screenshot_monospace_writer" "$APP_BIN" \
    --open .build/test-corpus/markdown/showcase_sample.md \
    --mode mono \
    --screenshot "$SHOT_MONO" \
    --smoke-exit

run_step "screenshot_floating_outline" "$APP_BIN" \
    --open .build/test-corpus/markdown/showcase_sample.md \
    --mode mono \
    --show-outline \
    --screenshot "$SHOT_OUTLINE" \
    --smoke-exit

python3 - \
    "$MODE" \
    "$TRIALS" \
    "$RESULTS_DIR" \
    "$XCTRACE_JSON" \
    "$REPORT_PATH" \
    "$SHOT_IDE" \
    "$SHOT_MONO" \
    "$SHOT_OUTLINE" \
    "$APPEARANCE_DIR" \
    "$V11_CLAUSES" \
    "$V12_CLAUSES" <<'PY'
import datetime
import glob
import json
import os
import re
import sys

mode = sys.argv[1]
trials = int(sys.argv[2])
results_dir = sys.argv[3]
xctrace_json_path = sys.argv[4]
report_path = sys.argv[5]
shot_paths = {
    "technical_ide": sys.argv[6],
    "monospace_writer": sys.argv[7],
    "floating_outline": sys.argv[8],
}
for surface in ("technical-ide", "monospace-writer"):
    for look in ("light", "dark"):
        name = f"{surface}-{look}"
        shot_paths[name.replace("-", "_")] = os.path.join(sys.argv[9], f"{name}.png")
v11_clauses_path = sys.argv[10]
v12_clauses_path = sys.argv[11]

def load_step(step_id):
    rc_path = os.path.join(results_dir, f"{step_id}.rc")
    log_path = os.path.join(results_dir, f"{step_id}.log")
    if not os.path.exists(rc_path):
        return {"ran": False, "exit_code": None, "log": ""}
    with open(rc_path, "r", encoding="utf-8") as f:
        rc = int(f.read().strip())
    with open(log_path, "r", encoding="utf-8", errors="replace") as f:
        log = f.read()
    return {"ran": True, "exit_code": rc, "log": log}

def parse_xctest_summary(log):
    executed = 0
    failures = 0
    skipped = 0
    for m in re.finditer(r"Test Case '-\[[^\]]+\]' (passed|failed|skipped)", log):
        status = m.group(1)
        executed += 1
        if status == "failed":
            failures += 1
        elif status == "skipped":
            skipped += 1
    return {
        "executed": executed,
        "failures": failures,
        "skipped": skipped,
    }

def parse_kv_line(log, prefix):
    result = {}
    for line in log.splitlines():
        if line.startswith(prefix):
            for token in line[len(prefix):].strip().split():
                if "=" in token:
                    k, v = token.split("=", 1)
                    result[k] = v
    return result

def all_matched(ratio):
    m = re.fullmatch(r"(\d+)/(\d+)", ratio or "")
    return m is not None and int(m.group(1)) == int(m.group(2)) > 0

def parse_bench_lines(log):
    benches = {}
    pattern = re.compile(
        r"^(.+?)\s+\|\s+warmup=(\d+)\s+trials=(\d+)\s+min=([0-9.]+)ms\s+median=([0-9.]+)ms\s+p95=([0-9.]+)ms\s+p99=([0-9.]+)ms\s+max=([0-9.]+)ms\s+errors=(\d+)\s+items=(\d+)"
    )
    for line in log.splitlines():
        m = pattern.match(line.strip())
        if m:
            benches[m.group(1)] = {
                "warmup": int(m.group(2)),
                "trials": int(m.group(3)),
                "min_ms": float(m.group(4)),
                "p50_ms": float(m.group(5)),
                "p95_ms": float(m.group(6)),
                "p99_ms": float(m.group(7)),
                "max_ms": float(m.group(8)),
                "errors": int(m.group(9)),
                "items": int(m.group(10)),
            }
    return benches

def check_png(path):
    if not os.path.isfile(path):
        return {"path": os.path.abspath(path), "exists": False, "bytes": 0, "valid_png": False}
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        sig = f.read(8)
    return {
        "path": os.path.abspath(path),
        "exists": True,
        "bytes": size,
        "valid_png": size > 0 and sig == b"\x89PNG\r\n\x1a\n",
    }

steps = {
    name: load_step(name)
    for name in [
        "v11_appearance_probe",
        "v11_tests",
        "v12_tests",
        "v12_random_sessions",
        "v12_text_sessions",
        "v12_random_lists",
        "preflight_corpus",
        "preflight_build_release_app",
        "preflight_codesign",
        "preflight_galleycore_no_appkit",
        "unit_oracles_tests",
        "oracle1_tests",
        "oracle1_live_probe",
        "oracle1_chrome_probe",
        "oracle2_tests",
        "oracle3_showcase_probe",
        "oracle3_unicode_probe",
        "oracle3_perf_and_tests",
        "oracle4_tests",
        "sanitizer_tsan",
        "sanitizer_asan",
        "oracle5_live_tests",
        "oracle5_perf_tests",
        "oracle6_input_probe",
        "oracle6_tests",
        "xctrace_audit",
        "oracle6_ax_inspect",
        "screenshot_technical_ide",
        "screenshot_monospace_writer",
        "screenshot_floating_outline",
    ]
}

xctrace_data = None
xctrace_pass = False
if mode == "full":
    if steps["xctrace_audit"]["exit_code"] == 0 and os.path.isfile(xctrace_json_path):
        with open(xctrace_json_path, "r", encoding="utf-8") as f:
            xctrace_data = json.load(f)
        xctrace_pass = xctrace_data.get("overall_status") == "PASS"

oracle_test_count = 0
for path in glob.glob("Tests/GalleyAppTests/Oracles/*.swift"):
    with open(path, "r", encoding="utf-8") as f:
        oracle_test_count += len(re.findall(r"^    func test", f.read(), re.MULTILINE))
unit_stats = parse_xctest_summary(steps["unit_oracles_tests"]["log"])
preflight_ok = (
    steps["preflight_corpus"]["exit_code"] == 0
    and steps["preflight_build_release_app"]["exit_code"] == 0
    and steps["preflight_codesign"]["exit_code"] == 0
    and steps["preflight_galleycore_no_appkit"]["exit_code"] == 0
    and steps["unit_oracles_tests"]["exit_code"] == 0
    and unit_stats["executed"] == oracle_test_count
    and unit_stats["failures"] == 0
    and unit_stats["skipped"] == 0
)

o1_tests = parse_xctest_summary(steps["oracle1_tests"]["log"])
o1_live = parse_kv_line(steps["oracle1_live_probe"]["log"], "live_probe_summary")
o1_chrome = parse_kv_line(steps["oracle1_chrome_probe"]["log"], "chrome_live_probe_summary")
o1_pass = (
    steps["oracle1_tests"]["exit_code"] == 0
    and o1_tests["executed"] >= 2
    and o1_tests["failures"] == 0
    and o1_tests["skipped"] == 0
    and steps["oracle1_live_probe"]["exit_code"] == 0
    and o1_live.get("byte_identical") == "true"
    and o1_live.get("ok") == "true"
    and steps["oracle1_chrome_probe"]["exit_code"] == 0
    and o1_chrome.get("ok") == "true"
)

o2_tests = parse_xctest_summary(steps["oracle2_tests"]["log"])
o2_pass = (
    steps["oracle2_tests"]["exit_code"] == 0
    and o2_tests["executed"] >= 4
    and o2_tests["failures"] == 0
    and o2_tests["skipped"] == 0
)

o3_showcase = parse_kv_line(steps["oracle3_showcase_probe"]["log"], "live_probe_summary")
o3_unicode = parse_kv_line(steps["oracle3_unicode_probe"]["log"], "live_probe_summary")
o3_tests = parse_xctest_summary(steps["oracle3_perf_and_tests"]["log"])
o3_benches = parse_bench_lines(steps["oracle3_perf_and_tests"]["log"])
o3_xctrace_ok = True
o3_xctrace_metrics = {"status": "skipped_headless_ci"}
if mode == "full":
    o3_xctrace_ok = (
        xctrace_pass
        and xctrace_data is not None
        and xctrace_data["gates"].get("hostile_50k_edit_p99_le_16ms") is True
        and xctrace_data["gates"].get("hostile_50k_hitches_over_16_67ms_eq_0") is True
        and xctrace_data["gates"].get("same_wrap_scroll_jump_eq_0pt") is True
    )
    if xctrace_data:
        o3_xctrace_metrics = {
            "status": "PASS" if o3_xctrace_ok else "FAIL",
            "edit_to_frame": xctrace_data["signpost_intervals"].get("edit -> parse -> layout -> frame"),
            "hostile_50k_hitches_over_16_67_ms": xctrace_data["hitches"].get("hostile_50k_over_16_67_ms"),
            "scroll_jump_max_pt": xctrace_data.get("scroll_jump_max_pt"),
        }
    else:
        o3_xctrace_metrics = {"status": "FAIL"}

o3_pass = (
    steps["oracle3_showcase_probe"]["exit_code"] == 0
    and o3_showcase.get("tk1_switches") == "0"
    and o3_showcase.get("unsupported_attrs") == "0"
    and o3_showcase.get("ok") == "true"
    and steps["oracle3_unicode_probe"]["exit_code"] == 0
    and o3_unicode.get("tk1_switches") == "0"
    and o3_unicode.get("unsupported_attrs") == "0"
    and o3_unicode.get("ok") == "true"
    and steps["oracle3_perf_and_tests"]["exit_code"] == 0
    and o3_tests["executed"] >= 4
    and o3_tests["failures"] == 0
    and o3_tests["skipped"] == 0
    and o3_xctrace_ok
)

o4_tests = parse_xctest_summary(steps["oracle4_tests"]["log"])
tsan_tests = parse_xctest_summary(steps["sanitizer_tsan"]["log"])
asan_tests = parse_xctest_summary(steps["sanitizer_asan"]["log"])
tsan_pass = (
    steps["sanitizer_tsan"]["exit_code"] == 0
    and tsan_tests["executed"] > 0
    and tsan_tests["failures"] == 0
    and tsan_tests["skipped"] == 0
)
asan_pass = (
    steps["sanitizer_asan"]["exit_code"] == 0
    and asan_tests["executed"] > 0
    and asan_tests["failures"] == 0
    and asan_tests["skipped"] == 0
)
tsan_status = "PASS" if tsan_pass else "FAIL" if mode == "full" else "skipped_headless_ci"
asan_status = "PASS" if asan_pass else "FAIL" if mode == "full" else "skipped_headless_ci"
o4_xctrace_ok = True
o4_xctrace_metrics = {"status": "skipped_headless_ci"}
if mode == "full":
    reload_iv = (xctrace_data or {}).get("signpost_intervals", {}).get("FSEvents -> Worktree diff -> coordinated reload", {})
    o4_xctrace_ok = xctrace_pass and reload_iv.get("count", 0) >= trials
    o4_xctrace_metrics = {
        "status": "PASS" if o4_xctrace_ok else "FAIL",
        "worktree_reload": reload_iv,
    }

o4_pass = (
    steps["oracle4_tests"]["exit_code"] == 0
    and o4_tests["executed"] >= 6
    and o4_tests["failures"] == 0
    and o4_tests["skipped"] == 0
    and "FAIL" not in (tsan_status, asan_status)
    and o4_xctrace_ok
)

o5_live = parse_xctest_summary(steps["oracle5_live_tests"]["log"])
o5_perf = parse_xctest_summary(steps["oracle5_perf_tests"]["log"])
o5_benches = parse_bench_lines(steps["oracle5_perf_tests"]["log"])
top3_match = re.search(r"Top-3=([0-9.]+)%\s+\((\d+)/(\d+)\)", steps["oracle5_live_tests"]["log"])
top3_pct = float(top3_match.group(1)) if top3_match else None
o5_xctrace_ok = True
o5_xctrace_metrics = {"status": "skipped_headless_ci"}
if mode == "full":
    o5_xctrace_ok = (
        xctrace_pass
        and xctrace_data is not None
        and xctrace_data["gates"].get("quick_switcher_35k_p99_le_10ms") is True
        and xctrace_data["gates"].get("workspace_switch_max_le_50ms") is True
        and xctrace_data["gates"].get("phys_footprint_drift_le_15mib") is True
        and xctrace_data["gates"].get("open_fd_delta_le_0") is True
    )
    if xctrace_data:
        o5_xctrace_metrics = {
            "status": "PASS" if o5_xctrace_ok else "FAIL",
            "quick_switcher_rank": xctrace_data["signpost_intervals"].get("Cmd+T query -> filter -> rank"),
            "workspace_switch": xctrace_data["signpost_intervals"].get("Workspace switch -> first interactive frame"),
            "resources_summary": xctrace_data.get("resources_summary"),
        }
    else:
        o5_xctrace_metrics = {"status": "FAIL"}

o5_pass = (
    steps["oracle5_live_tests"]["exit_code"] == 0
    and o5_live["executed"] >= 2
    and o5_live["failures"] == 0
    and o5_live["skipped"] == 0
    and (top3_pct is not None and top3_pct >= 85.0)
    and steps["oracle5_perf_tests"]["exit_code"] == 0
    and o5_perf["executed"] >= 2
    and o5_perf["failures"] == 0
    and o5_perf["skipped"] == 0
    and o5_xctrace_ok
)

o6_input = parse_kv_line(steps["oracle6_input_probe"]["log"], "input_live_probe_summary")
o6_tests = parse_xctest_summary(steps["oracle6_tests"]["log"])
o6_ax_ok = True
o6_ax_report = {"status": "skipped_headless_ci"}
if mode == "full":
    ax_step = steps["oracle6_ax_inspect"]
    ax_parsed = None
    if ax_step["exit_code"] == 0:
        try:
            ax_parsed = json.loads(ax_step["log"])
        except Exception:
            ax_parsed = None
    o6_ax_ok = (
        ax_step["exit_code"] == 0
        and ax_parsed is not None
        and ax_parsed.get("trusted") is True
        and ax_parsed.get("audit", {}).get("passed") is True
    )
    o6_ax_report = {
        "status": "PASS" if o6_ax_ok else "FAIL",
        "trusted": ax_parsed.get("trusted") if ax_parsed else False,
        "audit_passed": ax_parsed.get("audit", {}).get("passed") if ax_parsed else False,
        "discovery_elapsed_ms": ax_parsed.get("discoveryElapsedMs") if ax_parsed else None,
        "forbidden_token_matches": len(ax_parsed.get("audit", {}).get("forbiddenTokenMatches", [])) if ax_parsed else None,
        "suspicious_matches": len(ax_parsed.get("audit", {}).get("suspiciousMatches", [])) if ax_parsed else None,
    }

o6_pass = (
    steps["oracle6_input_probe"]["exit_code"] == 0
    and o6_input.get("ime_cases") == "15/15"
    and o6_input.get("stolen_keys") == "0"
    and all_matched(o6_input.get("focus_parity"))
    and o6_input.get("clipboard_md_ok") == "true"
    and o6_input.get("clipboard_rich_ok") == "true"
    and o6_input.get("clipboard_ref_ok") == "true"
    and o6_input.get("tk1") == "0"
    and o6_input.get("unsupported") == "0"
    and o6_input.get("ok") == "true"
    and steps["oracle6_tests"]["exit_code"] == 0
    and o6_tests["executed"] >= 2
    and o6_tests["failures"] == 0
    and o6_tests["skipped"] == 0
    and o6_ax_ok
)

# Coarse on purpose: a busy CI runner takes up to 125 ms for one of these actions, a real freeze takes seconds.
FREEZE_LIMIT_MS = 750.0
SINGLE_ACTION_BENCHMARKS = [
    "GalleyEditor.hostile_50k.line25000.per_keystroke",
    "GalleyEditor.hostile_50k.line25000.per_toggle",
    "GalleyEditor.hostile_50k.line25000.per_scroll_step",
    "Find.refresh.221881_matches",
    "QuickSwitcherPanel.updateQuery(80q x 35k)",
    "Workspace.hostile_50k.6_warm.per_switch",
    "Workspace.hostile_50k.10_evictions.rehydration",
    "Workspace.hostile_50k.return_to_unloaded",
    "GalleyEditor.hostile_50k.far_caret_jump",
]
caret_benches = parse_bench_lines(steps["unit_oracles_tests"]["log"])
freeze_benches = {
    name: {**o3_benches, **o5_benches, **caret_benches}.get(name, {}).get("max_ms") for name in SINGLE_ACTION_BENCHMARKS
}
freeze_pass = all(value is not None and value <= FREEZE_LIMIT_MS for value in freeze_benches.values())

test_results = {}
for step in steps.values():
    for m in re.finditer(r"Test Case '-\[\w+\.(\w+) (\w+)\]' (passed|failed|skipped)", step["log"]):
        test_results.setdefault(f"{m.group(1)}/{m.group(2)}", set()).add(m.group(3))

def check_clause(check):
    if check.startswith("full:"):
        return check_clause(check[len("full:"):]) if mode == "full" else "skipped_headless_ci"
    if check == "v1.0":
        return "PASS" if all([o1_pass, o2_pass, o3_pass, o4_pass, o5_pass, o6_pass]) else "FAIL"
    if check.startswith("step:"):
        return "PASS" if steps[check[len("step:"):]]["exit_code"] == 0 else "FAIL"
    return "PASS" if test_results.get(check) == {"passed"} else "FAIL"

def read_clauses(path):
    clauses = []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            oracle, sentence, checks = (part.strip() for part in line.split(" | "))
            clause = {"section": oracle} if "." in oracle else {"oracle": int(oracle)}
            clause["sentence"] = sentence
            if checks.startswith("manual:"):
                clause["status"] = "not_automated"
                clause["reason"] = checks[len("manual:"):].strip()
            else:
                clause["checks"] = {check: check_clause(check) for check in checks.split("; ")}
                results = set(clause["checks"].values())
                clause["status"] = "FAIL" if "FAIL" in results else "PASS" if "PASS" in results else "skipped_headless_ci"
            clauses.append(clause)
    return clauses

v11_clauses = read_clauses(v11_clauses_path)
v12_clauses = read_clauses(v12_clauses_path)
v11_pass = all(c["status"] != "FAIL" for c in v11_clauses) and steps["v11_tests"]["exit_code"] == 0
v12_pass = all(c["status"] != "FAIL" for c in v12_clauses) and steps["v12_tests"]["exit_code"] == 0

screenshots = {k: check_png(p) for k, p in shot_paths.items()}
screenshots_ok = (
    steps["screenshot_technical_ide"]["exit_code"] == 0
    and steps["screenshot_monospace_writer"]["exit_code"] == 0
    and steps["screenshot_floating_outline"]["exit_code"] == 0
    and all(v["valid_png"] for v in screenshots.values())
)

overall_pass = (
    preflight_ok
    and o1_pass
    and o2_pass
    and o3_pass
    and o4_pass
    and o5_pass
    and o6_pass
    and v11_pass
    and v12_pass
    and freeze_pass
    and screenshots_ok
)

report = {
    "generated_at_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "mode": mode,
    "overall_status": "PASS" if overall_pass else "FAIL",
    "preflight": {
        "status": "PASS" if preflight_ok else "FAIL",
        "corpus_generated": steps["preflight_corpus"]["exit_code"] == 0,
        "release_app_built": steps["preflight_build_release_app"]["exit_code"] == 0,
        "codesign_strict_verified": steps["preflight_codesign"]["exit_code"] == 0,
        "galley_core_zero_appkit": steps["preflight_galleycore_no_appkit"]["exit_code"] == 0,
        "unit_oracles_tests": {
            "exit_code": steps["unit_oracles_tests"]["exit_code"],
            **unit_stats,
        },
    },
    "oracles": {
        "oracle_1_lossless_git": {
            "status": "PASS" if o1_pass else "FAIL",
            "tests": o1_tests,
            "live_probe": o1_live,
            "chrome_live_probe": o1_chrome,
        },
        "oracle_2_cst_and_symbols": {
            "status": "PASS" if o2_pass else "FAIL",
            "tests": o2_tests,
        },
        "oracle_3_textkit2_and_xctrace": {
            "status": "PASS" if o3_pass else "FAIL",
            "latency_gates": "enforced" if mode == "full" else "skipped_headless_ci",
            "showcase_live_probe": o3_showcase,
            "unicode_live_probe": o3_unicode,
            "tests": o3_tests,
            "benchmarks": o3_benches,
            "xctrace": o3_xctrace_metrics,
        },
        "oracle_4_worktree_and_filesystem": {
            "status": "PASS" if o4_pass else "FAIL",
            "tests": o4_tests,
            "tsan": {"status": tsan_status, **tsan_tests},
            "asan": {"status": asan_status, **asan_tests},
            "xctrace": o4_xctrace_metrics,
        },
        "oracle_5_switcher_and_workspaces": {
            "status": "PASS" if o5_pass else "FAIL",
            "latency_gates": "enforced" if mode == "full" else "skipped_headless_ci",
            "live_tests": o5_live,
            "perf_tests": o5_perf,
            "top3_accuracy_pct": top3_pct,
            "benchmarks": o5_benches,
            "xctrace": o5_xctrace_metrics,
        },
        "oracle_6_input_ax_and_parity": {
            "status": "PASS" if o6_pass else "FAIL",
            "input_live_probe": o6_input,
            "tests": o6_tests,
            "ax_inspect_live": o6_ax_report,
        },
    },
    "v1_1_oracles": {
        "status": "PASS" if v11_pass else "FAIL",
        "sentences": v11_clauses,
        "appearance_live_probe": parse_kv_line(steps["v11_appearance_probe"]["log"], "appearance_live_probe_summary"),
    },
    "v1_2_oracles": {
        "status": "PASS" if v12_pass else "FAIL",
        "sentences": v12_clauses,
    },
    "freezes": {
        "status": "PASS" if freeze_pass else "FAIL",
        "limit_ms": FREEZE_LIMIT_MS,
        "slowest_ms": freeze_benches,
    },
    "sanitizers": {
        "tsan": {"status": tsan_status, "exit_code": steps["sanitizer_tsan"]["exit_code"], **tsan_tests},
        "asan": {"status": asan_status, "exit_code": steps["sanitizer_asan"]["exit_code"], **asan_tests},
    },
    "xctrace_summary": (
        xctrace_data
        if xctrace_data is not None
        else {"status": "skipped_headless_ci" if mode == "headless_ci" else "FAIL"}
    ),
    "screenshots": {
        "status": "PASS" if screenshots_ok else "FAIL",
        "files": screenshots,
    },
}

os.makedirs(os.path.dirname(os.path.abspath(report_path)), exist_ok=True)
tmp_report = f"{report_path}.tmp.{os.getpid()}"
with open(tmp_report, "w", encoding="utf-8") as f:
    json.dump(report, f, indent=2, sort_keys=True)
    f.write("\n")
os.replace(tmp_report, report_path)

print(f"\n=== Galley Acceptance Oracles Report ({mode}) ===")
print(f"overall_status: {report['overall_status']}")
print(f"preflight:      {report['preflight']['status']}")
for key, val in report["oracles"].items():
    print(f"{key}: {val['status']}")

def oracle_status(statuses):
    if "FAIL" in statuses:
        return "FAIL"
    if "PASS" in statuses:
        return "PASS"
    return "NOT AUTOMATED" if "not_automated" in statuses else "SKIPPED"

for version, clauses in (("v1.1", v11_clauses), ("v1.2", v12_clauses)):
    names = [f"section {c['section']}" if "section" in c else f"oracle {c['oracle']}" for c in clauses]
    for name in dict.fromkeys(names):
        statuses = [c["status"] for c, other in zip(clauses, names) if other == name]
        print(f"{version} {name}: {oracle_status(statuses)} ({', '.join(f'{statuses.count(s)} {s}' for s in sorted(set(statuses)))})")
    for clause in clauses:
        if clause["status"] == "FAIL":
            print(f"  FAIL {clause['sentence']}: {', '.join(k for k, v in clause['checks'].items() if v == 'FAIL')}")
print(f"freezes:        {report['freezes']['status']} (limit {FREEZE_LIMIT_MS:.0f} ms) {freeze_benches}")
print(f"screenshots:    {report['screenshots']['status']}")
print(f"report_path:    {os.path.abspath(report_path)}")

if not overall_pass:
    sys.exit(1)
PY
