# This script uses ReadTheDocs API to check the status of a ReadTheDocs build.
# It retrieves the latest build associated with the commit and waits until the build finishes.
# If the build fails, it outputs an error message with a link to the build logs.
builds_endpoint=${RTD_API_URL}/projects/${RTD_PROJECT}/builds/
echo "Checking build status:"
# Get the latest build for the specific commit. A commit can be built more than once,
# and the API lists builds newest first, so take the first build of the commit.
# We only list the N latest builds to avoid hitting the API rate limit.
endpoint=${builds_endpoint}?limit=${NUM_LATEST_BUILDS}
latest_build=$(
  curl -s $endpoint | \
    jq --arg commit "${COMMIT}" 'first(.results[] | select(.commit == $commit))'
)
# Check that builds exists and get build id
if [ -n "$latest_build" ]; then
  build_id=$(jq -r '.id' <<< $latest_build)
  echo "Found build for RTD project $RTD_PROJECT at commit $COMMIT. Build ID: $build_id"
else
  echo "::error::No builds found for RTD project $RTD_PROJECT at commit $COMMIT."
  exit 1
fi
# Function to get the build for a specific build id. This is used to check the status of the build in a loop.
get_build_for_id() {
  local endpoint=${builds_endpoint}${build_id}/
  curl -s "$endpoint"
}
# Loop until the build finishes
while true; do
  sleep 30 # Wait
  build=$(get_build_for_id)
  state=$(jq -r '.state.code' <<< $build)
  # If the state is not finished, or cancelled, continue the loop
  if [[ "$state" != finished && "$state" != cancelled ]]; then
    echo "Build still in progress..."
    continue
  elif [[ "$state" == cancelled ]]; then
    echo "::warning::Build for project '$RTD_PROJECT' associated to commit $COMMIT was cancelled."
    break
  elif [[ "$state" == finished ]]; then
    echo "Build finished."
    success=$(jq -r '.success' <<< $build)
    if [[ "$success" == true ]]; then
      echo "Build succeeded."
      break
    else
      build_url=$(jq -r '.urls.build' <<< $build)
      echo "::error::Build for project '$RTD_PROJECT' associated to commit $COMMIT failed. For further information, check the build logs: $build_url"
      exit 1
    fi
  else
    echo "ERROR: Unexpected build state: $state"
    exit 1
  fi
done