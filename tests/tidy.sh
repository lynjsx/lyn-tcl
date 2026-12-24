#!/bin/sh
# tests/tidy.sh <process> <folder> — Removes the temporary folder of a test run once its process is gone, also when somebody
# stopped it before it could do that itself.
trap '' INT TERM HUP
while kill -0 "$1" 2>/dev/null; do sleep 1; done
if [ -d "$2" ]; then
    chmod -R u+rwx "$2"
    rm -rf "$2"
fi
