# Open LoLa design

This describes the look of the macOS app and the web demo.

## The mark

The mark is one open notehead with a stem up and a stem down. Printed music
writes it that way when two players play the same note at the same time, which
is what a low-latency session is for. The two stems and the head also read as
the "lol" in "lola".

The wordmark is drawn from the same notehead and stems. It is not a font. The
name in running text is **Open LoLa**.

- The sources are the SVG files in `.github/assets/`.
  `tools/macos/generate_brand_assets.sh` draws the app icon and the social
  preview from them, and `--check` tells whether they are current.
- The mark is ink on yellow, ink on white, or white on ink. It gets no other
  colour, no outline and no shadow.
- `AppBrandSignatureView.swift` holds the same outlines for the app.

Open LoLa is an independent interoperability project. It is not affiliated with
or endorsed by the LoLa project, Conservatorio di Musica Giuseppe Tartini, or
GARR. The [LoLa system](https://lola.conts.it/) is a separate project. Naming it
here is attribution, not trademark clearance.

## What the app is for

Technicians and musicians set up a session, run it, and look at the result. The
column on the left has four steps, which can be opened in any order without
starting or allowing a run:

1. **Configure**: how to connect, the devices, and the other end.
2. **Check**: what the next run uses. This shows settings, not what the other
   end has agreed to.
3. **Run**: the state of the run, values from its report, and a preview of this
   Mac's own camera.
4. **Review**: whether the run finished and, separately, whether its report was
   validated.

Below them are the tools: Routing, Streams, Packets, Validation and Diagnostics.
Evidence opens a panel with what is measured and what is not. Options holds
refresh, appearance and settings.

The bar at the bottom has the state in words, More with dry run and validation,
the arming switch, and Start or Stop. A changed setting disarms, settings are
locked during a run, and stopping a real run asks first.

## The stage

The band above the four steps shows both ends of the session with the note
between them. It is the one loud element of the app.

| State | Band | Note |
|---|---|---|
| Nothing runs | dark | open |
| Armed, and the setup is complete | dark | open, yellow inside |
| A run is live | yellow | filled |

The band follows the process itself, so it stays yellow until a stopped run has
really ended. A dry run starts no media, and a validation or connection check is no
run, so none of them lights the band. The band shows that the
session's process runs. It does not show that media arrives at the other end; only
a validated report does. The state is always written out as well, in the page
title and in the bar at the bottom.

## Colour

| Role | Light | Dark |
|---|---|---|
| Page | `#FFFFFF` | `#1D1E21` |
| Side column | `#F1F2F4` | `#17181A` |
| Quiet fill | `#F6F7F8` | `#26282B` |
| Ink | `#121316` | `#F4F5F7` |
| Signal | `#FFE200` | `#FFE200` |

- Yellow means go, or live: the armed note, the switch, the state symbol in the
  bottom bar, Start run, and the band during a run. Nothing else is yellow. It
  carries ink text, never white, and is never a text colour on the page.
- Green is only for a validated result. A finished run or a complete setup is not
  green.
- Red is for failures and for Stop, orange for warnings. Each comes with a word
  and a symbol.
- Text, lines and surfaces have variants for the increased-contrast setting.
  Yellow stays the same; the ink on it turns black.

## Type and layout

The app uses the system font. Its wide cut is for the few things read from a
distance: page titles, the names of the two ends, the clock and measured values.
Everything else is 13 points, notes are 11.5. The fixed-width font is for
commands, paths and addresses.

All pages share one grid: section titles in a column on the left, their contents
in line to the right. Sections are divided by hairlines, not by boxes. In a narrow
window, or with the evidence panel open, titles move above their contents and side
columns below the main one.

## Words

Labels say what a thing is to the person using it, in plain words and in sentence
case. A button keeps its name everywhere. A missing value reads "Not measured".
Values from a report are never presented as live. Errors say what failed and what
to do, and the details stay available.

## Access

Buttons, menus, fields and switches keep keyboard use, focus and VoiceOver names.
Command-1 to Command-4 open the steps. No state is shown by colour alone. With
Reduce Motion the band changes without a fade.

## Checking a change

Tests whose sources are not published write offline pictures of every page when
`OPEN_LOLA_UI_RENDER_DIR` names a directory outside the repository. No test judges
layout, contrast or navigation: look at the pictures and at the running app. Only
the reviewed pictures belong in the repository. None of this shows that capture,
an exchange with another computer, physical delay, VoiceOver, signing or
distribution work.
