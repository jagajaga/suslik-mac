#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Sourced by bundle.sh and notarize.sh. Sparkle's helpers, then the framework, then the app, all with the same
# identity (inside out; no --deep).

SIGN_LIB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

sign_all() {   # sign_all <codesign args...>; signs Sparkle inside $APP
  local S="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  codesign --force "$@" "$S/XPCServices/Installer.xpc"
  codesign --force "$@" --preserve-metadata=entitlements "$S/XPCServices/Downloader.xpc"
  codesign --force "$@" "$S/Autoupdate"
  codesign --force "$@" "$S/Updater.app"
  codesign --force "$@" "$APP/Contents/Frameworks/Sparkle.framework"
}

sign_app() {   # sign_app <app> <codesign args...>; the app itself, with its entitlements
  local app="$1"
  shift
  codesign --force "$@" --entitlements "$SIGN_LIB_ROOT/Resources/Suslik.entitlements" "$app"
}
