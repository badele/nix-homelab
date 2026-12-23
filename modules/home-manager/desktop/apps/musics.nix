# Musics
{ lib, pkgs, ... }:
{

  nixpkgs.config = {
    allowUnfree = true;
    allowUnfreePredicate =
      pkg:
      builtins.elem (lib.getName pkg) [
        "reaper"
      ];
  };

  home.packages = with pkgs; [
    # Use this application with `pw-jack ardour` when using the JACK backend.
    ardour # Digital Audio Workstation (DAW) for recording, editing, mixing and mastering music

    # Use this application with `pw-jack lmms` when using the JACK backend.
    lmms-full # Linux MultiMedia Studio

    # Use this application with `pw-jack zrythm` when using the JACK backend.
    zrythm # Digital Audio Workstation (DAW) for recording, editing, mixing and mastering music

    # Use this application with `pw-jack reaper` when using the JACK backend.
    reaper # Digital Audio Workstation (DAW) for recording, editing, mixing and mastering music
    reaper-reapack-extension # Package manager for REAPER that allows you to easily install and manage scripts, extensions and themes
    reaper-sws-extension # Collection of actions, scripts and utilities to enhance the functionality of REAPER

    # carla # A fully-featured modular audio plugin host, with support for many audio plugin formats
    # easyeffects # A powerful audio effects processor for PipeWire and JACK, with a user-friendly interface
    pwvucontrol # A Qt5-based PipeWire volume control and session manager
    qpwgraph # A Qt5-based pipewire patchbay

    alsa-utils # A collection of utilities for configuring and using the ALSA sound system

    # Use this application with `pw-jack qtractor` when using the JACK backend.
    qtractor # Digital Audio Workstation (DAW) for recording, editing, mixing and mastering music

    wineWow64Packages.yabridge # A Wine-based VST bridge for Linux
    winetricks # A helper script to download and install various redistributable runtime libraries needed to run some programs in Wine

    yabridge # A Wine-based VST bridge for Linux
    yabridgectl # Command-line tool for yabridge

  ];
}
