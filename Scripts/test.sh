#!/bin/bash
set -euo pipefail

suite="${1:-all}"
case "$suite" in
    all) group="" ;;
    unit) group=UnitTests ;;
    git) group=GitIntegrationTests ;;
    ui) group=UIIntegrationTests ;;
    *) echo "Usage: $0 [unit|git|ui|all] [xcodebuild options...]" >&2; exit 2 ;;
esac
if (( $# > 0 )); then shift; fi

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repository_root"
results_root="${TEST_RESULTS_DIR:-$repository_root/.build/test-results}"
derived_data="${TEST_DERIVED_DATA:-$repository_root/.build/DerivedData}"
mkdir -p "$results_root"
run_directory="$(cd "$(mktemp -d "$results_root/$suite.XXXXXX")" && pwd)"
export TEST_RUNNER_GITEXTENSIONS_TEST_SHOW_WINDOWS="${GITEXTENSIONS_TEST_SHOW_WINDOWS:-0}"
echo "Test results: $run_directory"

bundle=GitExtensionsMacTests
ui="$bundle/UIIntegrationTests"
processors="$(sysctl -n hw.ncpu)"
workers="${TEST_WORKERS:-$(( processors > 4 ? processors / 2 : 2 ))}"

custom_selection=0
for argument in "$@"; do
    case "$argument" in -only-testing*|-skip-testing*) custom_selection=1 ;; esac
done

settings=(
    -project GitExtensionsMac.xcodeproj
    -scheme GitExtensionsMacTests
    -destination "platform=macOS"
    -derivedDataPath "$derived_data"
    CODE_SIGNING_ALLOWED=NO
)

if ! xcodebuild build-for-testing "${settings[@]}" -jobs "${TEST_BUILD_JOBS:-$workers}" "$@" > "$run_directory/build.log" 2>&1; then
    grep -E "error:|BUILD FAILED" "$run_directory/build.log" >&2 || tail -40 "$run_directory/build.log" >&2
    exit 1
fi

shards=(
    "RepositoryWorkflowTests RevisionIdentityTests"
    "RepositoryStatusTests RevisionComparisonTests"
    "ConflictResolutionTests FileStatusUITests"
    "DialogBehaviorTests AppSettingsTests RevisionGridTests"
    "CommitDialogTests SubmoduleDialogTests"
    "FileHistoryTests RepositoryFileEditorTests SettingsAndHistoryTests EmbeddedConsoleTests CommandLineTests FileViewerParityTests"
)

names=()
selections=()
if (( custom_selection )); then
    names+=(selected); selections+=("")
elif [[ "$suite" == unit || "$suite" == git ]]; then
    names+=("$suite"); selections+=("-only-testing:$bundle/$group")
else
    if [[ "$suite" == all ]]; then
        names+=(git-unit)
        selections+=("-only-testing:$bundle/GitIntegrationTests -only-testing:$bundle/UnitTests")
    fi
    remaining="-skip-testing:$bundle/GitIntegrationTests -skip-testing:$bundle/UnitTests"
    for index in "${!shards[@]}"; do
        selection=""
        for name in ${shards[$index]}; do
            selection+=" -only-testing:$ui/$name"
            remaining+=" -skip-testing:$ui/$name"
        done
        names+=("ui-$((index + 1))"); selections+=("$selection")
    done
    names+=(ui-remaining); selections+=("$remaining")
fi

run_shard() {
    local name="$1" selection="$2"
    shift 2
    local status=0
    TEST_RUNNER_GITEXTENSIONS_TEST_SHARD="$name" xcodebuild test-without-building "${settings[@]}" \
        -resultBundlePath "$run_directory/$name.xcresult" -parallel-testing-enabled YES -parallel-testing-worker-count 1 \
        $selection "$@" > "$run_directory/$name.log" 2>&1 || status=$?
    echo "$status" > "$run_directory/$name.status"
}

for index in "${!names[@]}"; do
    while (( $(jobs -rp | wc -l) >= workers )); do sleep 0.1; done
    run_shard "${names[$index]}" "${selections[$index]}" "$@" &
done
wait

failed=0
total=0
for name in "${names[@]}"; do
    log="$run_directory/$name.log"
    status="$(cat "$run_directory/$name.status" 2>/dev/null || echo missing)"
    summary="$(xcrun xcresulttool get test-results summary --path "$run_directory/$name.xcresult" --compact 2>/dev/null || echo '{}')"
    count="$(plutil -extract totalTestCount raw -o - - <<< "$summary" 2>/dev/null || echo 0)"
    total=$((total + count))
    if [[ "$status" != 0 ]] || (( count == 0 )); then
        failed=1
        echo "FAILED $name (status $status, $count tests): $log"
        grep -E " failed on |^✘|recorded an issue|: error:" "$log" | sort -u | head -40 || true
        xcrun xcresulttool get test-results summary --path "$run_directory/$name.xcresult" 2>/dev/null | grep '"failureText"' | cut -c1-600 | head -40 || true
    else
        echo "passed $name ($count tests)"
    fi
done
echo "$total tests in ${SECONDS}s"
exit "$failed"
