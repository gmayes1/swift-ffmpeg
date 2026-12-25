---
version: alpha
name: SwiftFFmpeg
description: "A command-line media toolkit that matches FFmpeg. It has no interface of its own."
---

# SwiftFFmpeg design

SwiftFFmpeg is a command line and a library. Its options and output copy FFmpeg's on purpose.

Layout follows Apple's [Human Interface Guidelines: Layout](https://developer.apple.com/design/human-interface-guidelines/layout), as revised on 9 September 2026. Read this file before changing anything people see. If it and Apple's page disagree, Apple's page wins: fix this file in the same change.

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

## If this gets a window or a screen

A playback window for `ffplay` would be the likely first case. Video fills the window without being stretched, and the controls float over it and hide.

Follow the Layout page in full. The rules that shape a first version:

- Start from system structures, such as `NavigationSplitView`, `TabView` or a `Form`.
- Put the most important thing at the top, on the leading edge.
- Choose layouts from size classes and available space, never from the device model or orientation.
- Stay inside the safe areas. Only backgrounds run past them.
- Use text styles so text follows Dynamic Type, and let rows stack as it grows.
- Set controls apart from content with Liquid Glass and scroll edge effects, not solid bars.
- On the Mac, keep controls and critical information away from the bottom of the window.

Then replace this section with the real design: colors, type, spacing, components and known gaps.
