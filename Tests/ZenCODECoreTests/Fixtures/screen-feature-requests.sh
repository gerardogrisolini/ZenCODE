#!/bin/sh
# Child of ScreenShareCaptureStopProcessTests (ScriptedFeature): a made-up
# feature that shares the screen. It logs each request to requests.log beside $0,
# which is the test's symlink in its own folder. It lists sample.screen, a source
# of live frames, sample.control, whose preflight says that the call needs them
# and may change them, and sample.plain, which declares nothing. A start of
# sample.screen sends one frame of the capture the request names, only to a host
# that takes its events, before it answers that it streams.
log="$(dirname "$0")/requests.log"

field() {
  printf '%s' "$line" | sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p"
}

answer() {
  printf '{"id":"%s","responseData":"%s"}\n' "$(field id)" "$(printf '%s' "$1" | base64 | tr -d '\n')"
}

tool() {
  printf '{"name":"sample.%s","description":"D","inputSchema":"{}"%s}' "$1" "$2"
}

while IFS= read -r line; do
  printf '%s\n' "$line" >> "$log"
  case "$(field operation) $(field toolName)" in
    'listTools '*)
      answer "{\"schemaVersion\":1,\"tools\":[$(
        tool screen ',"hostContract":{"liveFrames":{"guidance":"To act on the screen, use sample.control."}}'
      ),$(tool control ',"hostContract":{"requiresPreflight":true}'),$(tool plain '')]}" ;;
    'preflight sample.control')
      answer '{"ok":true,"preflight":{"liveFrames":{"requiresActiveCapture":true,"mayChangeFrames":true}}}' ;;
    *)
      case "$line" in
        *'"hostAcceptsEvents":true'*)
          case "$(field inputData | base64 -d)" in
            *'"start"'*)
              printf '{"id":"00000000-0000-4000-8000-000000000001","event":"screen.frame","attributes":{"captureID":"%s","sequence":"1","width":"768","height":"432","capturedAt":"2001-01-01T00:00:00Z","contentType":"image/jpeg"},"data":"/9j/4AAQ/9k="}\n' "$(field eventStreamID)" ;;
          esac ;;
      esac
      answer '{"ok":true,"output":{"streaming":true}}' ;;
  esac
done
