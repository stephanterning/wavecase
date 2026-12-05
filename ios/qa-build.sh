#!/bin/sh
set -eu

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

action=${1:-}
case "$action" in
    build|build-for-testing|test) shift ;;
    dir) [ "$#" -eq 1 ] || fail 'Usage: ios/qa-build.sh dir' ;;
    *) fail 'Usage: ios/qa-build.sh {build|build-for-testing|test|dir} [xcodebuild options]' ;;
esac

ios_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
if [ "$action" != dir ] && [ ! -d "$ios_dir/Wavecase.xcodeproj" ]; then
    fail 'Use a worktree containing ios/Wavecase.xcodeproj to build or test the iOS app.'
fi

qa_root=${WAVECASE_IOS_QA_ROOT:-$(git -C "$ios_dir" config --local --get wavecase.iosQaRoot 2>/dev/null || true)}
case "$qa_root" in
    /*) ;;
    *) fail 'Set wavecase.iosQaRoot in local Git config or set WAVECASE_IOS_QA_ROOT to an absolute path.' ;;
esac
[ -d "$qa_root" ] || fail "QA directory is unavailable: $qa_root"

case "$qa_root" in
    /Volumes/*)
        qa_device=$(stat -Lf '%d' "$qa_root")
        system_device=$(stat -f '%d' /Volumes)
        [ "$qa_device" != "$system_device" ] ||
            fail "QA volume is not mounted: $qa_root"
        ;;
esac

for option in "$@"; do
    case "$option" in
        -derivedDataPath|-derivedDataPath=*|-resultBundlePath|-resultBundlePath=*)
            fail "The QA helper sets the build and result paths: $option"
            ;;
    esac
done

run_dir=$(mktemp -d "${qa_root%/}/wavecase-ios-XXXXXXXX")
if [ "$action" = dir ]; then
    printf '%s\n' "$run_dir"
    exit 0
fi

mkdir "$run_dir/tmp"
export TMPDIR="$run_dir/tmp/"
printf 'Wavecase iOS QA directory: %s\n' "$run_dir" >&2
exec xcodebuild -project "$ios_dir/Wavecase.xcodeproj" -scheme Wavecase \
    -derivedDataPath "$run_dir/DerivedData" -resultBundlePath "$run_dir/Result.xcresult" \
    "$@" "$action"
