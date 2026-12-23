# Shared by the scripts here. Sourced, not run.

# The root of the repository, whatever folder a script is started from.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PROJECT="GitReflector.xcodeproj"
SCHEME="GitReflector"
# Where xcodebuild keeps what it builds.
DERIVED_DATA="${DERIVED_DATA:-build}"
# Everything with Swift sources in it.
SOURCES=(GitReflector GitReflectorActivity GitReflectorShared GitReflectorTests GitReflectorUITests ReflectorKit)

# With WARNINGS=deny a warning fails the build, as it does in CI.
XCODEBUILD_WARNINGS=()
SWIFTPM_WARNINGS=()
if [[ "${WARNINGS:-}" == "deny" ]]; then
  XCODEBUILD_WARNINGS=(SWIFT_TREAT_WARNINGS_AS_ERRORS=YES GCC_TREAT_WARNINGS_AS_ERRORS=YES)
  SWIFTPM_WARNINGS=(-Xswiftc -warnings-as-errors)
fi

# How to sign is in Config/Signing.xcconfig, and in the Local.xcconfig next to it if there is
# one. CODE_SIGN_IDENTITY and DEVELOPMENT_TEAM in the environment go before both.
XCODEBUILD_SIGNING=()
[[ -n "${CODE_SIGN_IDENTITY:-}" ]] && XCODEBUILD_SIGNING+=(CODE_SIGN_IDENTITY="$CODE_SIGN_IDENTITY")
[[ -n "${DEVELOPMENT_TEAM:-}" ]] && XCODEBUILD_SIGNING+=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")

# xcodebuild for this project.
project_xcodebuild() {
  xcodebuild \
    -project "$PROJECT" -scheme "$SCHEME" \
    -destination 'platform=macOS' -derivedDataPath "$DERIVED_DATA" \
    ${XCODEBUILD_SIGNING[@]+"${XCODEBUILD_SIGNING[@]}"} \
    ${XCODEBUILD_WARNINGS[@]+"${XCODEBUILD_WARNINGS[@]}"} \
    "$@"
}

# Says again what the tests in an xcodebuild log failed of. In GitHub Actions it is said as
# annotations of the job too, which can be read without the log.
report_test_failures() {
  local failures
  failures="$(grep -E '✘ Test .* recorded an issue|: error: -\[|differs from its picture in|There was no picture of' "$1" | sed -E "s|$ROOT/||g" | awk '!seen[$0]++' || true)"
  [[ -n "$failures" ]] || return 0
  echo
  echo "What failed:"
  echo "$failures"
  [[ "${GITHUB_ACTIONS:-}" == "true" ]] || return 0
  # A step keeps ten annotations, so the failures go into them a few at a time.
  local count per chunk
  count=$(($(echo "$failures" | wc -l)))
  per=$(((count + 8) / 9))
  for ((from = 1; from <= count; from += per)); do
    chunk="$(echo "$failures" | sed -n "${from},$((from + per - 1))p" | cut -c1-600)"
    chunk="${chunk//'%'/%25}"
    chunk="${chunk//$'\r'/%0D}"
    chunk="${chunk//$'\n'/%0A}"
    echo "::error title=Failed tests ${from} to $((from + per - 1 < count ? from + per - 1 : count)) of ${count}::${chunk}"
  done
}
