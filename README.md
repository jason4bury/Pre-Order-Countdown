<p align="center">
  <img src="assets/Pre-Order-Countdown.png" alt="Pre-order Countdown icon" width="128">
</p>

# Pre-order Countdown

Everything you've pre-ordered, and how many days until each one comes out.

![Version](https://img.shields.io/badge/version-v1.03-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Pre-Order-Countdown)

## ✨ Features

Pre-order Countdown is a PowerShell/WPF tool that keeps everything you've pre-ordered in one list and counts down the days until each one comes out, so you know what's coming, what you still have to pay and what should have turned up by now.

- **Countdowns**: a big days-to-go number on every row, the soonest first. Release dates can be a day, just a month, just a year, or not known yet.
- **Kinds**: 4K Blu-Ray, Blu-Ray, CD, DVD, Lego, PS5 or Other, with the edition (such as Steelbook or Collector's edition) and a cover picture if you want one.
- **Deposits and instalments**: for shops that let you pay in parts (such as Amazon), add when each instalment comes out (type it or pick it from a calendar) and how much, or the first date and how many to add one each month (leave the amount empty to split what's left evenly). Still to pay goes down as each one comes out, the banner warns you before the next, and the calendar file includes them.
- **The order details**: the shop, the order number (with a Copy button), the price, a web link, and whether it's paid for: not yet, a deposit (and how much), or in full, with what's still to pay.
- **Dates that move**: change a release date and the old one is kept, so the details show every change and the list says how often it has slipped.
- **Warnings in the app**: a banner lists what's out today and within the warning time (a week to start with), anything due this month, and anything whose day has passed but hasn't arrived.
- **On its way, Arrived, Cancelled**: one press each; Arrived notes the day, and the tabs keep what's on order, what has come and what you cancelled apart.
- **Find, kinds and tabs**: On order, Arrived, Cancelled and Everything; find (with Clear) looks in titles, editions, shops, order numbers and notes; a Kind filter.
- **Export**: the whole list as a spreadsheet (CSV, Excel-safe), and a calendar file (.ics) of the release dates for Outlook, Google Calendar or a phone.
- **Backups**: everything in one zip, and Restore puts one back (keeping a copy of what you had).
- **Light, dark or the same as Windows**, slim scroll bars, Help (F1) and About.

## 🖼️ Screenshots

![Pre-order Countdown main window](docs/screenshots/main-window.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.

## 📦 Installation

1. Download `Pre-order-Countdown-v1.03.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Pre-order Countdown.cmd** in the unzipped folder. It makes a **Pre-order Countdown** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Pre-order Countdown.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Pre-order Countdown v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Pre-order Countdown.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

`tools\Make-Icon.ps1 -Colour '#RRGGBB'` redraws the icon in the app's colour.

## 🚀 Usage

1. Start Pre-order Countdown (the shortcut, the Start menu, or **Pre-order Countdown.cmd**).
2. Press **Add pre-order** (Ctrl+N): what it is, the kind, the edition, and the release date (leave the day empty if only the month is known, and everything empty if it hasn't been announced). Add the shop, order number, price and whether it's paid if you like.
3. Watch the countdowns and the banner. When a date moves, **Change...** it: the old date is kept in the details.
4. Press **On its way** when the shop sends it and **Arrived** when it's here.
5. **Export...** saves a spreadsheet or a calendar file, and **Backup...** now and then keeps a copy of everything.

## ⚙️ Configuration

**Where settings live:** everything Pre-order Countdown stores is in `%APPDATA%\Pre-order Countdown\`. It stays on your PC and is never inside the repo or the `Builds\` folder, so rebuilding or updating can't touch it. Nothing is sent anywhere.

- `orders.json`: the pre-orders, with their date changes.
- `settings.json`: the warning time, the look and where the window was.
- `Pictures\`: the covers you chose, kept small.
- `Backups\`: what you had before a backup was put back.
- `Pre-order Countdown.log`: anything that went wrong.

**Settings** has how many days before a release date to warn you, and the look (Light, Dark or the same as Windows).

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
