#!/bin/bash

if [ "$#" -ne 1 ]; then
    echo "Usage: $0 MEDIA_ID" >&2
    exit 2
fi

osascript - "$1" <<'APPLESCRIPT'
on run argv
    set media_id to item 1 of argv

    tell application "Photos"
        activate
        spotlight media item id media_id
    end tell
end run
APPLESCRIPT
