#!/bin/sh
# Persistent feature used by FeaturePersistentProcessLifecycleTests. Emit events
# around an invocation, echo list/shutdown requests, exit on the exit tool, and
# answer the silent tool with an event only. The cancellable tool is answered
# when it is cancelled; any other cancellation is not, and emits an event.
tick='{"id":"11111111-1111-1111-1111-111111111111","event":"fixture.tick","attributes":{"n":"1"},"data":"AQID"}'
tock='{"id":"22222222-2222-2222-2222-222222222222","event":"fixture.tock"}'
late='{"id":"33333333-3333-3333-3333-333333333333","event":"fixture.late","attributes":{"after":"response"}}'
cancellable_id=
while IFS= read -r line; do
  request_id=$(printf '%s' "$line" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p')
  case "$line" in
    *'"toolName":"exit"'*) exit 0 ;;
    *'"toolName":"silent"'*) printf '%s\n' "$tick" ;;
    *'"toolName":"cancellable"'*)
      cancellable_id=$request_id
      printf '%s\n' "$tick" ;;
    *'"operation":"cancel"'*)
      if [ "$request_id" = "$cancellable_id" ]; then
        printf '{"id":"%s","error":"cancelled by the host"}\n' "$request_id"
      else
        printf '%s\n' "$tock"
      fi ;;
    *'"operation":"invoke"'*)
      printf '%s\n' "$tick" "$tock"
      printf '{"id":"%s","responseData":"b2s="}\n' "$request_id"
      printf '%s\n' "$late" ;;
    *) printf '{"id":"%s","responseData":"b2s="}\n' "$request_id" ;;
  esac
done
