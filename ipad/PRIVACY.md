# Privacy

*OrcaSlicer for iPad, December 2026*

**In short:** the app has no ads, no analytics and no tracking, and the maintainer of this port receives no data from it. Your models and settings stay on your iPad and in the places you choose.

## What is stored, and where

- **Models, projects, G-code and presets** are in the app's own storage on the iPad. If you pick a folder in iCloud Drive or Files, the app also keeps files there, under the rules of that service.
- **Printer addresses, user names, passwords and API keys** are part of your printer presets, as in the desktop program. A preset you export can contain them, so look before you share one.
- **Your Orca Cloud sign-in** is kept in the iPad's Keychain and is tied to this iPad.
- **Logs** stay on the iPad, and nothing is sent when the app crashes. You can pack the logs yourself (Help, Troubleshoot Center) and attach them to a report.

Deleting the app deletes its storage, but not the folder you picked.

## Who the app talks to

| When | Who | What is sent |
|---|---|---|
| You send a print, look for printers or open a printer's page | Your printer or print server, at the address you entered or found on your network | The G-code and what the printer needs, such as its API key |
| Your printer is reached through an online service you set up, such as Obico or SimplyPrint | That service | The same |
| You sign in to Orca Cloud | `orcaslicer.com` servers, run by the OrcaSlicer project | Your sign-in and, if you agree to syncing, your presets |
| You browse Orca Cloud for preset bundles or plugins | The same servers | Your request |
| You run Help, Network Test | Bing and GitHub, as in the desktop program | A plain request, to see whether the connection works |
| You open a help or wiki link | The website that opens, such as `orcaslicer.com`, `youtube.com` or `bambulab.com` | What every website gets, such as your IP address |
| You run a plugin | Whatever that plugin contacts | Up to the plugin. Install only plugins you trust |

Orca Cloud is optional, and Stealth Mode in the preferences switches it off. What Orca Cloud does with your data is up to the OrcaSlicer project, not to this port.

The app asks for access to the local network, because it can't reach your printer without it. It does not check for updates.

## Reporting a problem

Issues on GitHub are public. The app's "Report issue" link fills in only the version and the system. Please remove private details from logs and projects before you attach them.

## Changes

Changes to this note are in the history of this file.
