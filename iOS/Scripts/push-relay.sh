#!/bin/bash
# Copies the push relay's address and credential into the app, for the lyrics Live Activity in the CarPlay Dashboard.
# They stay out of this public repository: the first build reads them from 1Password into the gitignored
# PushRelay.json. A build without them updates the Live Activity only while Muskey is in front.
set -u
src="$SRCROOT/PushRelay.json"
op="$SRCROOT/../Scripts/op-env.sh"
if [ ! -s "$src" ] && [ -x "$op" ]; then
    credential=$("$op" op read -n "op://Agent/Muskey push relay/credential" 2>/dev/null) || credential=""
    url=$("$op" op read -n "op://Agent/Muskey push relay/url" 2>/dev/null) || url=""
    if [ -n "$credential" ] && [ -n "$url" ]; then
        (umask 077; CREDENTIAL="$credential" URL="$url" /usr/bin/python3 -I -c \
            'import json, os, sys; json.dump({"url": os.environ["URL"], "credential": os.environ["CREDENTIAL"]}, sys.stdout)' > "$src")
    fi
fi
dest="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/PushRelay.json"
if [ -s "$src" ]; then cp "$src" "$dest"; else rm -f "$dest"; fi
