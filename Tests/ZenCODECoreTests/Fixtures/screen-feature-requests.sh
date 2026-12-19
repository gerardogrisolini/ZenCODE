#!/bin/sh
# Child of ScreenShareCaptureStopProcessTests (ScriptedFeature). It logs each request
# to requests.log beside $0, which is the test's symlink in its own folder, and
# answers each one as a macos.screen that streams. The reply is the base64 of
# {"ok":true,"output":{"streaming":true}}.
log="$(dirname "$0")/requests.log"
while IFS= read -r line; do
  printf '%s\n' "$line" >> "$log"
  request_id=$(printf '%s' "$line" | sed -n 's/.*"id":"\([^"\]*\)".*/\1/p')
  printf '{"id":"%s","responseData":"eyJvayI6dHJ1ZSwib3V0cHV0Ijp7InN0cmVhbWluZyI6dHJ1ZX19"}\n' "$request_id"
done
