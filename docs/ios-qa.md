# Isolated iOS QA builds

Choose an existing scratch directory and set its absolute path once per local clone. All worktrees in that clone share the setting.

```sh
git config --local wavecase.iosQaRoot /path/to/QA
```

Use `WAVECASE_IOS_QA_ROOT` to override the setting for one run or when building a source export. The helper stops if the configured directory is unavailable or its external volume is unmounted.

Run `./ios/qa-build.sh dir` from any worktree to allocate an isolated directory for test fixtures, media, or other temporary files. When the worktree includes the Wavecase Xcode project, use the same helper for isolated builds and tests:

```sh
./ios/qa-build.sh build -configuration Debug \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

Run simulator tests only on iPhone 17 Pro. Reuse one simulator and its installed iOS runtime across runs. For XCTest, use `-destination "id=<iPhone 17 Pro simulator UDID>"` to select that device even if it has been renamed.

The helper also accepts `test` and `build-for-testing`. It prints the run directory and writes Derived Data, the result bundle, and build scratch files there. Keep the results you need and remove completed scratch runs when you no longer need them. Routine builds use Xcode's regular Derived Data location.
