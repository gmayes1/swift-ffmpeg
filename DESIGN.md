---
version: alpha
name: SwiftFFmpeg
description: "A command-line media toolkit that matches FFmpeg. It has no interface of its own."
---

# SwiftFFmpeg design

SwiftFFmpeg is a command line and a library. Its options and output copy FFmpeg's on purpose.

This file takes Apple's [Human Interface Guidelines: Layout](https://developer.apple.com/design/human-interface-guidelines/layout), as revised on 9 September 2026, and settles what it means for a command line and the pictures it draws. Read it before changing anything people see. If it and Apple's page disagree, Apple's page wins: fix this file in the same change.

## Terminal output

- Match FFmpeg and FFprobe exactly where scripts read the output. Compatibility comes before taste.
- Where there is no FFmpeg format to match, lead with the result and put one fact on each line.
- Errors go to standard error and name the option that caused them.
- Don't depend on the terminal's width or on color alone.

## Pictures the filters draw

- `drawtext` and `drawbox` put things exactly where the caller says. Don't move them to respect a safe area.
- Scopes and visualizers follow FFmpeg's layout so results can be compared.
- In examples, keep text inside 60 px at the top and bottom and 80 px at the sides of a 1920 × 1080 frame. Apple asks for the same margins, in points, on a TV.

## Before you finish

1. Compare the output with `ffmpeg` for the same arguments.
2. Read new help text in an 80-column terminal.

## If `ffplay` gets a real window

1. **The video is the window.** It keeps its proportions, with black where they don't match, and it resizes from any edge.
2. **Controls float over it on Liquid Glass and hide** when the pointer rests. Use the clear style with dimming behind it, because video can be any color.
3. **Play, the scrubber and time go together**, raised well above the bottom edge, which a Mac window can push off the screen. Every one has FFplay's own key.
4. **Captions move up** when the controls appear, so neither covers the other.
5. **Stream details open in an inspector** on the trailing side, video first, then audio, then subtitles. They never cover the picture.
6. In full screen, nothing important goes behind the camera housing.
7. FFplay's options still decide the window's size and position when someone gives them.

Then replace this section with the real screens and their known gaps.
