#!/bin/bash
# Tests the connection code on Linux: needs swiftc, openssl, python3 and its websockets and aiohttp packages.
set -e
cd "$(dirname "$0")"
T=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null; [ -n "$KEEP" ] && tail -n 20 "$T"/*.log; rm -rf "$T"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=tv -keyout "$T/key.pem" -out "$T/cert.pem" 2>/dev/null
touch "$T"/{1,2,3,4,5}.log
python3 fake_tv.py 127.0.0.1 "$T/1.log" &
python3 fake_tv.py 127.0.0.2 "$T/2.log" --modern --cert "$T/cert.pem" "$T/key.pem" &
python3 fake_tv.py 127.0.0.3 "$T/3.log" --refuse &
python3 fake_virgin.py 127.0.0.4 "$T/4.log" &
python3 fake_sky.py 127.0.0.6 "$T/5.log" &
python3 fake_sky.py 127.0.0.7 "$T/6.log" mini &
${SWIFTC:-swiftc} -swift-version 5 -o "$T/test" ../ios/Sources/{TVLink,Scenes,MQTT,VirginAccount,SkyLink}.swift main.swift
"$T/test" "$PWD/relay.py" "$T/1.log" "$T/2.log" "$T/4.log" "$T/5.log"
