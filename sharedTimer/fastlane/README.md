fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## iOS

### ios cancel_review

```sh
[bundle exec] fastlane ios cancel_review
```

Remove the currently-waiting-for-review version from review so metadata/screenshots become editable again

### ios update_metadata

```sh
[bundle exec] fastlane ios update_metadata
```

Upload metadata only (release notes etc.), no binary/screenshots/submission changes

### ios update_screenshots

```sh
[bundle exec] fastlane ios update_screenshots
```

Upload screenshots only, no binary/metadata/submission changes

### ios update_app_clip_header

```sh
[bundle exec] fastlane ios update_app_clip_header
```

Put appclip/header.png on every App Clip card localization of the editable version

### ios testflight_setup

```sh
[bundle exec] fastlane ios testflight_setup
```

Set up the TestFlight group and What to Test for the current build. `release` already does this; run it alone to fix up a build uploaded before. Idempotent.

### ios submit_beta

```sh
[bundle exec] fastlane ios submit_beta
```

Submit the already-uploaded build for review. Binary + metadata must already be up (via `release`); use this after setting the App Clip Default Experience in App Store Connect (required by hand every version). Idempotent — no-ops if already in review.

Submit the build `beta` put in TestFlight: create this version on App Store Connect if needed, upload its metadata, attach the build and submit (manual release)

### ios resubmit

```sh
[bundle exec] fastlane ios resubmit
```



### ios beta_build

```sh
[bundle exec] fastlane ios beta_build
```

Archive and sign the current version for the App Store into ./build (no upload)

### ios beta

```sh
[bundle exec] fastlane ios beta
```

Upload the build in ./build to TestFlight for the internal group, with release notes as What to Test. Never submits for App Review.

### ios release

```sh
[bundle exec] fastlane ios release
```

Archive, upload, and submit the current version for App Store review. After `beta` uploaded this build number, use `submit_beta` instead (a second upload of the same build is refused).

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
