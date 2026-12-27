# Security policy

This page covers the iPad app in the folder `ipad/`. Problems that also exist in the desktop program should go to the OrcaSlicer team, as [their policy](../SECURITY.md) describes.

## Report a problem

Please do not open a public issue for a security problem. Use GitHub's private form instead: **[Report a vulnerability](https://github.com/JoeBobtx/OrcaSlicer-for-iPad/security/advisories/new)**. Only the maintainer sees it.

Helpful details:

- what an attacker could do, and what they need for it (a project file you open, a device on the same network, a plugin, …);
- the steps or a sample file that show it;
- the app's version (menu, Help, About) and your iPadOS version.

Please leave passwords, API keys and access codes out of the report.

## What to expect

One person maintains this project in their spare time. You should get a first answer within about two weeks. Once a fix is out, the advisory is published, with credit to you if you like.

## Which versions get fixes

Only the newest state of the branch `ipad`. There are no older versions with separate fixes.

## Good to know

- Plugins are Python programs that run inside the app. Install only plugins you trust.
- Many printers on a home network accept commands without a password. Don't open your printer's port to the internet.
