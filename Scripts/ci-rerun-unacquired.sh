#!/bin/bash
# Runs the jobs of a workflow run again when GitHub never gave them a runner.
#
# GitHub cancels a hosted job that gets no runner within 15 minutes
# (actions/runner-images#15291). It happens to the macOS jobs, no step runs, and
# the workflow run fails although nothing failed. This script follows the run
# until it passes, fails for a reason of its own, is superseded, or reaches the
# maximum number of attempts. A job that got a runner and failed is never run
# again: a real failure stays a failure.
#
# It waits for the outcome of every attempt itself, because GitHub documents that
# what the GITHUB_TOKEN triggers starts no other workflow: the end of an attempt
# requested here may not start rerun-unacquired.yml again.
#
# Usage: GH_REPO=owner/name GH_TOKEN=... Scripts/ci-rerun-unacquired.sh <run-id>
#
# RERUN_MAX_ATTEMPTS (default 20) and RERUN_POLL_SECONDS (default 60) change the
# limits. Needs gh and jq, which GitHub's Ubuntu runners have.
# Used by .github/workflows/rerun-unacquired.yml.
set -euo pipefail

if [[ $# -ne 1 || ! "$1" =~ ^[0-9]+$ || -z "${GH_REPO:-}" ]]; then
    echo "Usage: GH_REPO=owner/name $0 <run-id>" >&2
    exit 2
fi

run_id="$1"
max_attempts="${RERUN_MAX_ATTEMPTS:-20}"
poll_seconds="${RERUN_POLL_SECONDS:-60}"
max_api_failures=10
api_failures=0
# The last attempt that was run again: until GitHub shows a later one, the state
# read is still the old one.
rerun_attempt=0

# Notes a failed API call and waits; gives up after too many in a row.
api_failed() {
    api_failures=$((api_failures + 1))
    if [[ $api_failures -ge $max_api_failures ]]; then
        echo "::error::$1 failed $api_failures times in a row; giving up on run $run_id."
        exit 1
    fi
    echo "$1 failed ($api_failures/$max_api_failures); trying again."
    sleep "$poll_seconds"
}

while true; do
    if ! run="$(gh api "repos/$GH_REPO/actions/runs/$run_id")"; then
        api_failed "Reading the run"
        continue
    fi
    status="$(jq -r '.status' <<< "$run")"
    conclusion="$(jq -r '.conclusion' <<< "$run")"
    attempt="$(jq -r '.run_attempt' <<< "$run")"

    if [[ "$status" != "completed" || "$attempt" -le "$rerun_attempt" ]]; then
        api_failures=0
        sleep "$poll_seconds"
        continue
    fi

    # `cancelled` is a run that a newer push or the operator stopped. A run whose
    # jobs got no runner ends as `failure`.
    if [[ "$conclusion" != "failure" ]]; then
        echo "Attempt $attempt of run $run_id ended as $conclusion: nothing to run again."
        exit 0
    fi

    if ! jobs="$(gh api "repos/$GH_REPO/actions/runs/$run_id/jobs?filter=latest&per_page=100")"; then
        api_failed "Reading the jobs"
        continue
    fi
    unsuccessful='.jobs[] | select(.conclusion | IN("success", "skipped", "neutral") | not)'
    unacquired='(.conclusion == "cancelled" and (.runner_id // 0) == 0 and (.steps | length) == 0)'
    failed_jobs="$(jq -r "$unsuccessful | select($unacquired | not) | .name" <<< "$jobs")"
    unacquired_jobs="$(jq -r "$unsuccessful | select($unacquired) | .name" <<< "$jobs")"
    if [[ -n "$failed_jobs" ]]; then
        echo "Attempt $attempt of run $run_id has jobs that failed on a runner; not running it again:"
        printf '%s\n' "$failed_jobs"
        exit 0
    fi
    if [[ -z "$unacquired_jobs" ]]; then
        echo "Attempt $attempt of run $run_id failed, but no job was left without a runner."
        exit 0
    fi

    # Running an old run again would cancel the newer one of the same branch,
    # which shares its concurrency group.
    query="$(jq -r '"branch=\(.head_branch | @uri)&event=\(.event)&per_page=20"' <<< "$run")"
    workflow_id="$(jq -r '.workflow_id' <<< "$run")"
    if ! runs="$(gh api "repos/$GH_REPO/actions/workflows/$workflow_id/runs?$query")"; then
        api_failed "Reading the newer runs"
        continue
    fi
    newer="$(jq -r --argjson run "$run" '
        [.workflow_runs[]
            | select(.run_number > $run.run_number and .head_repository.id == $run.head_repository.id)
            | .run_number] | max // empty' <<< "$runs")"
    if [[ -n "$newer" ]]; then
        echo "Run #$newer of the same branch is newer: not running $run_id again."
        exit 0
    fi

    if [[ "$attempt" -ge "$max_attempts" ]]; then
        echo "::warning::No runner took these jobs in $attempt attempts; run them again by hand: ${unacquired_jobs//$'\n'/, }"
        exit 0
    fi

    echo "Attempt $attempt: no runner took ${unacquired_jobs//$'\n'/, }. Running again."
    if ! gh api --silent -X POST "repos/$GH_REPO/actions/runs/$run_id/rerun-failed-jobs"; then
        api_failed "Running the jobs again"
        continue
    fi
    api_failures=0
    rerun_attempt="$attempt"
    sleep "$poll_seconds"
done
