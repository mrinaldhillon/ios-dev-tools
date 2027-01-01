#!/bin/sh
# ci_post_xcodebuild.sh: Xcode Cloud runs it after every xcodebuild command, failed or not.
# To use it, copy it into the folder ci_scripts beside your Xcode project or workspace, and chmod +x it.
# It prints where the build came from and, after a failed test action, the failed tests, so that the
# build's log holds them. It always exits 0: xcodebuild's own exit code decides the build.

echo "workflow ${CI_WORKFLOW:-?}, ${CI_GIT_REF:-no branch or tag}, commit ${CI_COMMIT:-?}"
echo "build ${CI_BUILD_URL:-?}"

if [ "${CI_XCODEBUILD_ACTION:-}" = "test-without-building" ] &&
	[ "${CI_XCODEBUILD_EXIT_CODE:-0}" != "0" ] &&
	[ -n "${CI_RESULT_BUNDLE_PATH:-}" ]; then
	summary="$(mktemp)" || exit 0
	if xcrun xcresulttool get test-results summary --path "$CI_RESULT_BUNDLE_PATH" --compact >"$summary"; then
		echo "failed tests:"
		plutil -extract testFailures json -r -o - "$summary" || cat "$summary"
	else
		echo "xcresulttool could not read $CI_RESULT_BUNDLE_PATH"
	fi
	rm -f "$summary"
fi
exit 0
