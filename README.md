# PulseCare

A native macOS app that shows what is using your storage and helps you clean it up. You scan, review what it found, and choose what to remove. Nothing is selected for you.

> [!WARNING]
> PulseCare is early software (0.2.1) that can move and delete files. It has been tested on only one Mac. Keep a backup, and start with something small.

## What it does

- **Smart Care:** scans caches, logs and security settings together, and groups cleanup results by app or folder.
- **Cleanup:** caches, logs, Xcode files, developer caches, project build folders, old device backups and Trash.
- **Clutter:** large files, old files, exact duplicates, similar photos and downloads.
- **Applications:** uninstall an app with its related files, find leftovers, and check for updates.
- **Space Map:** see which folders take up the most room.
- **Protection:** review security settings, browsing traces and saved Wi-Fi networks. It is not an antivirus.
- **Health:** CPU, memory, storage, battery and network speed.

Some features are partial, and the app says so where that applies.

## How it handles your files

Cleanup scans only read. When you choose **Move to Trash**, PulseCare first records where each item came from, so **Put Back** can return it. Space is freed only when you empty Trash.

Some actions are permanent and skip Trash:

- deleting items from Trash
- deleting browsing traces
- deleting simulators
- some maintenance tasks, such as Homebrew cleanup

PulseCare asks you to confirm before it runs any of these.

## Privacy

- There is no account, analytics or tracking.
- Scans run on your Mac, and results are not uploaded.
- **Checking for app updates** goes online. It sends Apple the IDs of your App Store apps and your region, contacts the update feeds of other apps, and asks Homebrew if you have it.

## Build it

There is no ready-made download yet. You need macOS 13 or later, Xcode and Python 3.

```sh
git clone https://github.com/reypratama8/PulseCare.git
cd PulseCare/outputs/PulseCare
./scripts/build.sh
open dist/PulseCare.app
```

It has been built only on Apple silicon.

To review Trash, Safari and Mail data, or to use Put Back, turn on **System Settings → Privacy & Security → Full Disk Access** for PulseCare, then reopen it. The app is not signed with a developer certificate, so macOS may forget this after each build. If it does, remove PulseCare from the list and add it again.

## Run the tests

You also need Node.js.

```sh
./scripts/test.sh
```

## Command line

The build also creates `dist/pulsectl`, which can scan but never removes files. This lists the duplicates in your Downloads folder:

```sh
./dist/pulsectl scan duplicates --root "$HOME/Downloads"
```

Run `./dist/pulsectl` on its own to see every command.

## License

[MIT](LICENSE). PulseCare includes code adapted from PureMac, also under MIT. See [THIRD_PARTY_NOTICES.md](outputs/PulseCare/THIRD_PARTY_NOTICES.md).
