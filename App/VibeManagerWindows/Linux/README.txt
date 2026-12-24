Polyvibe for Linux - tar.gz archive
===================================

The simplest is the AppImage, Polyvibe-linux-x86_64.AppImage: make it executable,
open it, and it adds itself to the applications menu. This archive holds the same
program, to run in place or to install.

Ubuntu 24.04 or later is needed, or an equivalent distribution, on an x86_64
processor, with GTK 4.14, libsecret and libcurl. The web view needs WebKitGTK 6.0;
without it, the rest of Polyvibe works.


Running or installing
---------------------

In place, from the extracted folder:

    ./Polyvibe

Or for your account, without administrator rights, with an entry in the
applications menu (Development):

    ./install.sh

The program goes to ~/.local/lib/polyvibe. Settings > Updates says whether this
version looks for the next ones. If it does, it opens their page, since only the
AppImage updates itself. If not, they are at
https://github.com/hadrienl/polyvibe-dev/releases

To move to a new version, close Polyvibe and run the install.sh of the new
archive. To remove it:

    ~/.local/lib/polyvibe/install.sh --uninstall


What works
----------

Claude Code and Codex sessions, the conversation and the message field, the
agent's terminal and the side terminals, the web view, the inspector, the menus,
the settings, icons and themes, avatars, notifications and their sounds,
dictation and reading aloud (its voice is downloaded in Settings). An agent can
also drive the web view, and Polyvibe asks you before it acts on another site.

Not there yet: the iPhone companion.


Your data
---------

It is in ~/.local/share/com.hadrienl.VibeManager and stays there when you change
version or remove Polyvibe. To try Polyvibe without touching it:

    VIBE_DATA_DIRECTORY="$HOME/polyvibe-trial" ./Polyvibe

Licences: LICENSE.txt and THIRD-PARTY-NOTICES.txt.
