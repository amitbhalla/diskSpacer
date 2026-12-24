#!/bin/bash
# shot.sh out.png [pid] : screenshot of one diskSpacer window only, of the given process if there are several
set -eu
id=$(swift "$(dirname "$0")/window_id.swift" ${2:-})
[ -n "$id" ] && screencapture -x -o -l "$id" "$1" && sips -Z 1600 "$1" >/dev/null
