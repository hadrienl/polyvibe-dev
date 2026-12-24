Polyvibe for Windows - portable archive
=======================================

Nothing to install: Polyvibe runs from this folder. For a shortcut in the Start
menu and a removal from Windows, take Polyvibe-windows-x64-setup.exe instead.

Windows 10 (version 1809) or later is needed, 64-bit.


Opening Polyvibe
----------------

1. Extract the file you downloaded: right-click the .zip, then
   "Extract All...". Put the folder where you want to keep it.

2. In the extracted folder, double-click Polyvibe.exe.
   - Windows SmartScreen warns you, because the program is not signed: click
     "More info", then "Run anyway". Before that, check your download:
     https://polyvibe.dev/en/docs/code-signing.html
   - Polyvibe needs the Windows App Runtime 1.5, from Microsoft, which this
     archive does not contain. If it is missing, Polyvibe says so and offers
     Microsoft's page. Its installer for x64 is also at this address: run it
     once, then open Polyvibe.exe again.
     https://aka.ms/windowsappsdk/1.5/1.5.250108004/windowsappruntimeinstall-x64.exe
   - The web view needs Microsoft Edge WebView2, which Windows 11 already has.
     If it is missing, the web view says where to download it.


What works
----------

Claude Code and Codex sessions, the conversation and the message field, the
agent's terminal and the side terminals, the web view, the inspector, the menus,
the settings, icons and themes, avatars, notifications and their sounds,
dictation and reading aloud. An agent can also drive the web view, and Polyvibe
asks you before it acts on another site.

Not there yet: the iPhone companion.


Changing version, removing
--------------------------

Settings > Updates says whether this version looks for the next ones. If it does,
Polyvibe installs the one you accept with its installer: it then moves to the
Start menu, and this folder is no longer used. If not, new versions are at
https://github.com/hadrienl/polyvibe-dev/releases

To change version by hand, or to remove it: close Polyvibe, stop the agents left
running in the background, then replace or delete the folder.

Your data is not in it: it is in %LOCALAPPDATA%\com.hadrienl.VibeManager and
stays there. To try Polyvibe without touching it, open Polyvibe.exe from
PowerShell with a folder of its own:

    $env:VIBE_DATA_DIRECTORY = "C:\Users\you\polyvibe-trial"
    .\Polyvibe.exe

Licences: LICENSE.txt and THIRD-PARTY-NOTICES.txt.
