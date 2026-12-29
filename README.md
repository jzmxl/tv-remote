# TV Remote

An ad-free iPhone remote for LG webOS TVs. It controls one TV or several at once, straight over Wi-Fi, with no account, server or Home Assistant.

- **Install:** download `TVRemote.ipa` from the latest release and sign it with your own certificate.
- **First run:** turn the TVs on, open the app on the same Wi-Fi, tap Add, then choose Accept on each TV.
- **Turning on:** the TV needs "Turn on via Wi-Fi" switched on, and the app must have connected to it once.

`ios/Sources/TVLink.swift` holds the TV connection. `test/run.sh` tests it on Linux against pretend TVs. Every push to `main` builds the app and tries it in a simulator.

The pairing message comes from [aiowebostv](https://github.com/home-assistant-libs/aiowebostv) (Apache 2.0).
