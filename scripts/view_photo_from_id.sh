osascript <<'APPLESCRIPT'
set media_id to "64ABACCE-8613-42BE-87D8-39E00CE9A69D/L0/001"

tell application "Photos"
    activate
    spotlight media item id media_id
end tell
APPLESCRIPT
