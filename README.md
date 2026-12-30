# TV Remote

An ad-free iPhone remote for LG webOS TVs. It controls one TV or several at once, straight over Wi-Fi, with no account, server or Home Assistant.

- **Look:** your TVs sit at the top showing what is on, and their colours light the keys below. Tap a TV to turn it to face you or away. Turn the dial for volume. Settings has a choice of colours.
- **Needs:** an iPhone on iOS 26 or later.
- **Install:** download `TVRemote.ipa` from the latest release and sign it with your own certificate.
- **First run:** turn the TVs on, open the app on the same Wi-Fi, tap Add, then choose Accept on each TV.
- **Extras:** the Quick tab has scenes, sound, picture and screen settings, messages, YouTube links and photos. Siri, Shortcuts, widgets and Control Centre work too.
- **Virgin box:** a TV 360 box can take the channel, guide and arrow keys. Sign in to Virgin in the settings of its TV. Those keys go through Virgin's online service.
- **Sky Q box:** main boxes and Minis take the same keys straight over Wi-Fi, with no account. Add one in the settings of its TV.
- **Turning on:** the TV needs "Turn on via Wi-Fi" switched on, and the app must have connected to it once.

`ios/Sources/TVLink.swift` holds the TV connection. `test/run.sh` tests it on Linux against pretend TVs. Every push to `main` builds the app and tries it in a simulator.

The bar along the bottom moves like [Lens Navbar Card](https://github.com/donsebby/lens-navbar-card) by Sebastian Rinn (MIT).

The pairing message comes from [aiowebostv](https://github.com/home-assistant-libs/aiowebostv) (Apache 2.0).

The Virgin TV 360 messages follow [lghorizon-python](https://github.com/Sholofly/lghorizon-python) (MIT).

The Sky Q messages follow [sky-remote](https://github.com/dalhundal/sky-remote) and [pyskyqremote](https://github.com/RogerSelwyn/skyq_remote) (MIT).

This app is unofficial, and not connected with LG, Virgin Media or Sky.
