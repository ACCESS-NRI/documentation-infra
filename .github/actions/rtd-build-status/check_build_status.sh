#!/usr/bin/env bash
# This script uses the ReadTheDocs API to check the status of a ReadTheDocs build.
# It retrieves the latest build associated with the commit and waits until the build finishes.
# If the build fails, it outputs an error message with a link to the build logs.
#
# Required environment variables:
#   RTD_API_URL  Base URL of the RTD API (e.g. https://readthedocs.org/api/v3)
#   RTD_PROJECT  RTD project slug
#   COMMIT       Commit SHA to look for
# Optional environment variables:
#   PR_NUM                Pull request number (if running on a PR)
#   POLL_INTERVAL         Seconds between build status checks (default: 20)
#   BUILD_TIMEOUT         Max seconds to wait for the build to finish (default: 3600)
#
# Outputs (written to $GITHUB_OUTPUT):
#   canonical_url  Canonical URL to use when building the documentation
#   is_cancelled   "true" if the RTD build was cancelled, "false" otherwise

set -euo pipefail

: "${RTD_API_URL:?RTD_API_URL is required}"
: "${RTD_PROJECT:?RTD_PROJECT is required}"
: "${COMMIT:?COMMIT is required}"
PR_NUM="${PR_NUM:-}"
POLL_INTERVAL="${POLL_INTERVAL:-20}"
BUILD_TIMEOUT="${BUILD_TIMEOUT:-900}" # 15 minutes
GITHUB_OUTPUT="${GITHUB_OUTPUT:-/dev/stdout}"
GITHUB_STEP_SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"

RTD_API_URL="${RTD_API_URL%/}"

# GET request to the RTD API, retrying on transient failures. Prints the body.
rtd_get() {
    curl -sS --fail --retry 3 --retry-delay 2 "$1"
}

# Get RTD project info
project_endpoint="${RTD_API_URL}/projects/${RTD_PROJECT}/"
if ! project_info=$(curl -sS --retry 3 --retry-delay 2 "$project_endpoint"); then
    echo "::error::Could not reach the ReadTheDocs API at $project_endpoint."
    exit 1
fi
detail=$(jq -r '.detail // empty' <<< "$project_info")
if [ -n "$detail" ]; then
    echo "::error::ReadTheDocs project '$RTD_PROJECT' does not exist ($detail). Please check the 'rtd-project' input."
    exit 1
fi

# Get default URL and URL versioning scheme
base_url=$(jq -r '.urls.documentation' <<< "$project_info")
versioning_scheme=$(jq -r '.versioning_scheme' <<< "$project_info")
echo "Base URL: $base_url"
echo "URL versioning scheme: $versioning_scheme"

# Get the latest build for the specific commit. A commit can be built more than once,
# and the API lists builds newest first, so take the first build of the commit.
# We only list the 10 latest builds to avoid hitting the API rate limit.
builds_endpoint="${project_endpoint}builds/"
build_id=$(
    rtd_get "${builds_endpoint}?limit=10" |
        jq -r --arg commit "$COMMIT" 'first(.results[] | select(.commit == $commit) | .id) // empty'
)

if [ -z "$build_id" ]; then
    # If no build exists, the link checker runs on a locally-built site
    warning_message="No build found for RTD project $RTD_PROJECT at commit $COMMIT. Running the link checker on a locally-built site, with its canonical URL set as the default URL. Note some links may fail because the corresponding pages (e.g. new pages) don't exist on the default website yet."
    echo "::warning::$warning_message"
    cat >> "$GITHUB_STEP_SUMMARY" <<EOF
## Checking links on a local build
> [!WARNING]
> $warning_message
EOF
    echo "Canonical URL: $base_url"
    {
        echo "canonical_url=$base_url"
        echo "is_cancelled=false"
    } >> "$GITHUB_OUTPUT"
    exit 0
fi
echo "Found build for RTD project $RTD_PROJECT at commit $COMMIT. Build ID: $build_id"

# Poll the build until it finishes
build_endpoint="${builds_endpoint}${build_id}/"
is_cancelled=false
timeout=$((SECONDS + BUILD_TIMEOUT))
while true; do
    sleep "$POLL_INTERVAL"
    build=$(rtd_get "$build_endpoint")
    state=$(jq -r '.state.code' <<< "$build")
    case "$state" in
        finished)
            if [ "$(jq -r '.success' <<< "$build")" == true ]; then
                echo "Build succeeded."
                break
            fi
            build_url=$(jq -r '.urls.build' <<< "$build")
            echo "::error::Build for project '$RTD_PROJECT' associated to commit $COMMIT failed. For further information, check the build logs: $build_url"
            exit 1
            ;;
        cancelled)
            echo "::warning::Build for project '$RTD_PROJECT' associated to commit $COMMIT was cancelled. No link checking will be performed."
            is_cancelled=true
            break
            ;;
        triggered | cloning | installing | building | uploading)
            echo "Build still in progress (state: $state)..."
            ;;
        *)
            echo "::error::Unexpected build state: $state"
            exit 1
            ;;
    esac
    if [ "$SECONDS" -ge "$timeout" ]; then
        echo "::error::Timed out after ${BUILD_TIMEOUT}s waiting for build $build_id of project '$RTD_PROJECT' to finish."
        exit 1
    fi
done

echo "is_cancelled=$is_cancelled" >> "$GITHUB_OUTPUT"
if [ "$is_cancelled" == true ]; then
    exit 0
fi

# Get Canonical URL
if [ -n "$PR_NUM" ]; then
    canonical_url="https://${RTD_PROJECT}--${PR_NUM}.org.readthedocs.build/"
    if [ "$versioning_scheme" == 'multiple_versions_without_translations' ]; then
        canonical_url+="$PR_NUM/"
    fi
else
    canonical_url="$base_url"
fi
echo "Canonical URL: $canonical_url"
echo "canonical_url=$canonical_url" >> "$GITHUB_OUTPUT"
