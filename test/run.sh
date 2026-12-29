#!/bin/bash
# Tests the connection code on Linux: needs swiftc, openssl, python3 and its websockets package.
set -e
cd "$(dirname "$0")"
T=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null; [ -n "$KEEP" ] && tail -n 20 "$T"/*.log; rm -rf "$T"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=tv -keyout "$T/key.pem" -out "$T/cert.pem" 2>/dev/null
touch "$T"/{1,2,3}.log
python3 fake_tv.py 127.0.0.1 "$T/1.log" --box 127.0.0.4 &
python3 fake_tv.py 127.0.0.2 "$T/2.log" --modern --cert "$T/cert.pem" "$T/key.pem" &
python3 fake_tv.py 127.0.0.3 "$T/3.log" --refuse &
${SWIFTC:-swiftc} -swift-version 5 -o "$T/test" ../ios/Sources/{TVLink,BoxLink,Scenes}.swift main.swift
"$T/test" "$PWD/relay.py" "$T/1.log" "$T/2.log"
