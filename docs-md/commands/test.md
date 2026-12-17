---
title: test
description: Condition evaluation utility
section: 1
---

# aerospace-edge test

Condition evaluation utility

## Synopsis

```synopsis
aerospace-edge test [-h|--help] <lhs> = <rhs>
aerospace-edge test [-h|--help] <lhs> ~= <rhs>
```

## Description

The `test` utility evaluates the expression and, if it evaluates to true, returns a zero (true) exit status; otherwise it returns 1 (false).

The utility is inspired by the builtin `/bin/test` utility.

`<lhs> = <rhs>`

: Tests that `<lhs>` equals to `<rhs>`.

`<lhs> ~= <rhs>`

: Tests that `<lhs>` contains case insensitive `<rhs>` regex. The command fails if `<lhs>` is not of type string.

To negate the result, use [`test-not`](test-not.md).

## Examples

Test if the application ID equals to Chrome: `aerospace-edge test %{app-bundle-id} = com.google.Chrome`

Test if the application name contains "chrome" (case insensitive): `aerospace-edge test %{app-name} ~= chrome`

## Arguments

`<lhs>`

: The left hand side of the expression. The left hand side must be one of the interpolation variables (see below).

`<rhs>`

: An integer, a boolean (`true`/`false`), a regex, or just a plain string. The way the expression is interpreted depends on the type of `<lhs>` and the infix operator.

## Interpolation Variables

%{window-id}

: Number. Window unique ID

%{window-id-native}

: Number. macOS native window ID (`CGWindowID`). Useful for integration with other tools that operate on native window IDs. macOS native tabs are separate windows under the hood. With [`experimental-native-tabs`](../guide.md#experimental-native-tabs) on, AeroSpace-edge treats the whole tab group as a single window with a stable `%{window-id}`, and `%{window-id-native}` changes whenever another tab is brought to the front. With it off (the default), `%{window-id-native}` equals `%{window-id}`. Different apps implement tabs differently. Apps that use native tabs: Finder.app, Terminal.app. Apps that don't use native tabs: Safari. Third-party apps usually don't use native tabs

%{window-title}

: String. Window title

%{window-is-fullscreen}

: Boolean. Is window in fullscreen by `aerospace-edge fullscreen` command

%{window-layout}

: String. An alias for `%{window-parent-container-layout}`

%{window-parent-container-layout}

: String. The layout (`v_tiles`, `h_tiles`, `v_accordion`, `h_accordion`, `floating`) of the window’s parent container.

%{app-bundle-id}

: String. Application unique identifier. [Bundle ID](https://developer.apple.com/documentation/appstoreconnectapi/bundle_ids)

%{app-name}

: String. Application name

%{app-pid}

: Number. [UNIX process identifier](https://en.wikipedia.org/wiki/Process_identifier)

%{app-exec-path}

: String. Application executable path

%{app-bundle-path}

: String. Application bundle path

%{workspace}

: String. Name of the belonging workspace

%{workspace-is-focused}

: Boolean. `true` if the workspace has focus

%{workspace-is-visible}

: Boolean. `true` if the workspace is visible. A workspace can be visible but not focused in a multi-monitor setup

%{workspace-root-container-layout}

: String. The layout (`v_tiles`, `h_tiles`, `v_accordion`, `h_accordion`) of the workspace’s root container

%{monitor-id}

: 1-based Number. Sequential number of the belonging monitor

%{monitor-appkit-nsscreen-screens-id}

: 1-based index of the belonging monitor in `NSScreen.screens` array. Useful for integration with other tools that might be using `NSScreen.screens` ordering (like sketchybar).

%{monitor-name}

: String. Name of the belonging monitor

%{monitor-is-main}

: Boolean. `true` if the monitor is main.

## Exit Codes

0

: The expression has evaluated to `true`.

1

: The expression has evaluated to `false`.

>1

: An error occurred. For instance, when `<rhs>` type doesn’t match `<lhs>` type, or if the `test` subcommand couldn’t be parsed.
