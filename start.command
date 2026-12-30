#!/bin/zsh
cd "$(dirname "$0")"
(sleep 2 && open "http://127.0.0.1:3840") &
exec node server.mjs
