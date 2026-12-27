# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.04] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Your list and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.03] - 2026-12-26

### Changed
- Behind the scenes only: notes in the code now explain each place where the app ignores a problem on purpose (for example when it can't read the Windows light or dark setting, it simply uses the light look). Nothing works differently.
- Easier-to-see scrollbars in the light look: the scrollbar handle is darker, so it stands out from the page. The dark look is unchanged.

## [1.02] - 2026-12-25

### Changed
- **Help** now names every button: Add a pre-order (in the empty list), Clear picture and Copy order number.

## [1.01] - 2026-12-14

### Changed
- The window opens bigger (1792 x 1114, or the whole screen on a smaller one), so every box shows in full.

## [1.00] - 2026-12-14
First release.

### Added
- A list of pre-orders: title, kind (4K Blu-Ray, Blu-Ray, CD, DVD, Lego, PS5 or Other), edition, release date (a day, a month, a year or not known yet), shop, order number, price, paid (not yet, deposit or instalments, or in full), web link, notes and a cover picture.
- Instalments: when each payment comes out (typed or picked from a calendar) and how much (or the first date and how many, one a month, with what's left split evenly). Still to pay counts down as they come out; the row shows the next one, the banner warns before it, the details tick off the ones paid, and the CSV and calendar files include them.
- Countdowns: a big days-to-go number on each row, the soonest first; On order, Arrived, Cancelled and Everything tabs with counts; find with Clear; a Kind filter.
- Release date changes kept with the day they were made, shown in the details and counted on the row.
- Warnings in the app: a banner for what's out today and within the warning time (with what's still to pay), anything due this month, and anything out but not arrived.
- On its way, Arrived (notes the day), Cancelled and Back on order buttons; Open link and Copy order number.
- Export the list as Excel-safe CSV, and the release dates as a calendar file (.ics).
- Backup and restore (one zip), Settings (warning days, look), Help and About.
