#!/bin/sh
# Feature of the tests of the tool contract: it lists its tools, answers
# preflights and invocations by tool name, one-shot and with --serve, and logs
# every request but --list-tools to requests.log beside $0, which is the test's
# symlink in its own folder, as "operation|tool|working directory|input", then
# "|gated:<tool>" when the host says it processed the gate of the call.
# It also accepts fixture.alias, which it does not list. While a file named
# "hold" is beside $0, the list of the tools creates "listing" and waits.
log="$(dirname "$0")/requests.log"

hold() {
  while [ -e "$(dirname "$0")/hold" ]; do
    : > "$(dirname "$0")/listing"
    sleep 0.05
  done
}

tool() {
  printf '{"name":"fixture.%s","description":"D","inputSchema":"{}"%s}' "$1" "$2"
}

list_tools() {
  gated=',"hostContract":{"requiresPreflight":true}'
  printf '{"schemaVersion":1,"tools":['
  for name in gated shell allowed refused future missing garbage silent; do
    tool "$name" "$gated"
    printf ','
  done
  tool plain ',"hostContract":{"effect":"observation"}'
  printf ','
  tool verified ''
  printf ','
  tool malformed ''
  printf ']}\n'
}

reply() {
  case "$1 $2" in
    'preflight fixture.gated')
      printf '{"ok":true,"preflight":{"authorization":{"kind":"operation","title":"Fixture","command":"fixture gated","destructive":true},"liveFrames":{"requiresActiveCapture":false,"mayChangeFrames":true}}}\n' ;;
    'preflight fixture.shell')
      printf '{"ok":true,"preflight":{"authorization":{"kind":"shellCommand","command":"rm -rf x"}}}\n' ;;
    'preflight fixture.allowed' | 'preflight fixture.alias') printf '{"ok":true,"preflight":{}}\n' ;;
    'preflight fixture.unknown') printf '{"ok":false,"error":"Unknown feature tool: fixture.unknown"}\n' ;;
    'preflight fixture.refused') printf '{"ok":false,"error":"Invalid argument: path."}\n' ;;
    'preflight fixture.future') printf '{"ok":true,"preflight":{"authorization":{"kind":"future"}}}\n' ;;
    'preflight fixture.missing') printf '{"ok":true}\n' ;;
    'preflight fixture.garbage') printf 'not json\n' ;;
    'invoke fixture.verified')
      printf '{"ok":true,"output":"done","verification":{"invocation":"check all","succeeded":true,"summary":"passed"}}\n' ;;
    'invoke fixture.malformed') printf '{"ok":true,"output":"done","verification":{"succeeded":"yes"}}\n' ;;
    'listTools '*) list_tools ;;
    *) printf '{"ok":true,"output":"done"}\n' ;;
  esac
}

field() {
  printf '%s' "$line" | sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p"
}

case "$1" in
  --list-tools)
    hold
    list_tools ;;
  --preflight | --invoke)
    printf '%s|%s|%s|%s\n' "${1#--}" "$2" "$4" "$(cat)" >> "$log"
    [ "$2" = fixture.silent ] && exec sleep 60
    reply "${1#--}" "$2"
    [ "$1 $2" = '--preflight fixture.unknown' ] && exit 1
    [ "$2" = fixture.refused ] && exit 1
    exit 0 ;;
  --serve)
    while IFS= read -r line; do
      operation=$(field operation)
      name=$(field toolName)
      if [ "$operation" = listTools ]; then
        hold
      else
        gate=$(field hostGatedToolName)
        printf '%s|%s|%s|%s%s\n' "$operation" "$name" "$(field workingDirectoryPath)" \
          "$(field inputData | base64 -d)" "${gate:+|gated:$gate}" >> "$log"
      fi
      [ "$name" = fixture.silent ] && continue
      printf '{"id":"%s","responseData":"%s"}\n' "$(field id)" "$(reply "$operation" "$name" | base64 | tr -d '\n')"
    done ;;
esac
