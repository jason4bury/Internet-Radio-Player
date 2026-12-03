<p align="center">
  <img src="assets/Internet-Radio-Player.png" alt="Internet Radio Player icon" width="128">
</p>

# Internet Radio Player

Listen to thousands of free internet radio stations, from the BBC to the other side of the world.

![Version](https://img.shields.io/badge/version-v1.00-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Internet-Radio-Player)

## ✨ Features

Internet Radio Player is a PowerShell/WPF tool for listening to radio stations over the internet: the BBC and the rest of the UK a click away, and tens of thousands more from all over the world. It plays them through Windows' own media player, so there's nothing else to install.

- **UK stations**: the most popular stations in the UK, BBC ones included, with quick picks for **BBC**, **Pop**, **Rock**, **Dance**, **News and talk**, **Classical**, **Jazz and soul**, **Oldies**, **60s** to **00s**, **Country and folk** and **Local**. The list is kept for a day, so it's there at once.
- **Search the world**: find stations anywhere by name, kind of music (jazz, 80s, classical ...) and country.
- **Free station list**: stations come from [radio-browser.info](https://www.radio-browser.info), a free list kept up to date by its users. No account, key or subscription.
- **What's on now**: the song name the station sends with its stream, and for BBC stations the programme and the song from the BBC's own Sounds data.
- **Songs heard**: every song you've heard, newest first, with the time and the station. **Copy** the name or **Find on YouTube**.
- **Favourites**: click the star beside any station. Put them in your own order, rename them, **Add your own...** station by its web address (stream, `.pls`, `.m3u` or `.m3u8`), **Import...** a station list and **Export...** your favourites as an `.m3u8` playlist for VLC and other players.
- **Recently played**: the last 50 stations you played.
- **Sleep timer**: stops the radio after 15 minutes up to 2 hours, fading out over the last 20 seconds.
- Works with Windows' media keys and the volume pop-up, which shows the station and song. If a station drops out, it tries again by itself.
- Station logos, a **Find in this list** box with **Clear**, the option to play the last station when the app opens, and keys: **Space**, **M**, **+** and **-**, **Ctrl+F**.
- Remembers the window's size and place; light and dark looks (or follow Windows), Help and an About box.

## 🖼️ Screenshots

![Internet Radio Player main window](docs/screenshots/main-window.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.

## 📦 Installation

1. Download `Internet-Radio-Player-v1.00.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Internet Radio Player.cmd** in the unzipped folder. It makes a **Internet Radio Player** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Internet Radio Player.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry (if the version lives in a file of its own, add `"VersionFile": "src\\<file>.ps1"` to `build.json`; that file can call it `$script:<Name>Version`), runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Internet Radio Player v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Internet Radio Player.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start Internet Radio Player (the shortcut, the Start menu, or **Internet Radio Player.cmd**).
2. **UK stations** shows the most popular UK stations. Pick **BBC** (or another quick pick) to see just those, or type in **Find in this list**.
3. Double-click a station (or pick it and press **Play**). **Stop** stops it, the slider sets the volume and the speaker button turns the sound off and on.
4. Click the star beside a station to keep it in **Favourites**.
5. **Search the world** finds stations anywhere: type a name or a kind of music, pick a country, and press **Search**.
6. **Sleep** stops the radio by itself after the time you pick.

Keys: **Space** play or stop, **M** sound off and on, **+** and **-** volume, **Ctrl+F** the Find box.

Some stations stop working, change address, or only play in their own country. If one won't play, try another: popular stations are often in the list more than once.

## ⚙️ Configuration

**Where settings live:** everything Internet Radio Player stores is in `%APPDATA%\Internet Radio Player\`. It stays on your PC and is never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch it.

- `settings.json`: the volume, the last station, the look, what you searched for last and the window.
- `favourites.json`: your favourite stations, in your order.
- `recent.json`: the stations you played lately.
- `songs-heard.json`: the songs you've heard (the last 300).
- `Station list\`: the UK station list and the list of countries, so they show at once.
- `Logos\`: the station logos, fetched once.
- `Internet Radio Player.log`: what was played and anything that went wrong.

**What goes over the internet:** the station list comes from radio-browser.info, and when you play a station from it the app tells radio-browser.info which one (that's how the list knows which stations are popular; their API asks players to do this). Nothing about you is sent. Logos and the radio itself come from the stations, and BBC programme and song names from the BBC. Your favourites, songs heard and settings stay on your PC.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
