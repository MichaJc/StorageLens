# StorageLens

> [!WARNING]
> **Disclaimer: use at your own risk.** StorageLens has been tested and should work, but nothing is
> guaranteed. It is provided "as is", without warranty of any kind. The author is not liable for any
> damage, data loss or other harm that results from using it, including files that are moved or deleted.
> By using StorageLens you accept this risk. Keep a backup of your Mac, as with any tool that cleans files.
> See [LICENSE](LICENSE) for the full terms.

A macOS app that shows what fills your disk, cleans it carefully, and explains what your Mac is doing.
Everything stays on your Mac. Nothing is deleted without your confirmation.

- **See where space goes:** a full scan with a sunburst chart, categories, the largest files, and what
  grew between scans. It also explains "System Data": other volumes, snapshots, swap and purgeable space.
- **Free space safely:** removed items go to a **Holding** folder first, where you can restore them.
  They are only deleted for good when you confirm it there.
- **Understand problems:** why the Mac is slow, the network, health, crashes, what keeps it awake,
  permissions, startup items, and Spotlight.
- **Optional advice from Claude** through your own Claude Code login. You see the exact text before
  anything is sent.

Requires macOS 14 or later on Apple silicon and the Xcode Command Line Tools. Xcode itself is not needed.
So far it has mainly been tested on macOS 27. If something does not work on your Mac, please open an issue.

## Install

```bash
xcode-select --install          # once, if the command line tools are missing
git clone https://github.com/MichaJc/StorageLens.git
cd StorageLens
./build.sh
open StorageLens.app
```

On first launch, a setup guide walks you through Full Disk Access, the Claude connection and the main tools.
You can open it again any time from **Help > Setup Guide**.

To keep the app in Applications, drag `StorageLens.app` there once. From then on, `./build.sh` updates that
copy whenever StorageLens is not running.

### Updates
StorageLens remembers which commit it was built from and where its source folder is. Once a day, when it
opens, it runs `git fetch` in that folder to see whether GitHub has newer commits. Fetching downloads them
into git's own records and changes none of your files. If there are new commits, the Overview says so and
**How to update** copies the command to run:

```bash
cd <source folder> && git pull --ff-only && ./build.sh
```

StorageLens never installs updates by itself. You can check by hand with **StorageLens > Check for Updates…**,
or turn the automatic check off in the setup guide. The check sends nothing about you or your Mac; GitHub
only sees an ordinary `git fetch` request.

### Keeping macOS permissions across rebuilds
macOS forgets permissions such as Full Disk Access when an app's signature changes. To give the app a stable
signature, create a local certificate once:

1. Open **Keychain Access > Certificate Assistant > Create a Certificate**.
2. Name: `StorageLens Signing`. Identity type: **Self-Signed Root**. Certificate type: **Code Signing**.
3. Run `./build.sh`. Choose **Always Allow** if asked about the key.
4. Grant Full Disk Access once more.

Without the certificate the app is signed ad hoc and still works. You only have to grant permissions again
after each rebuild.

## Tools

### Storage
| Tool | What it does |
|------|--------------|
| Overview | Used and free space, Holding, swap and snapshots, the "Needs attention" check, space by category |
| Free up space | Everything the other tools could free, ranked from easy to careful, with a button to each tool |
| Where is the rest? | What a file scan cannot see: APFS volumes, snapshots, swap, purgeable space |
| Hidden space | Large items in places people rarely look: Docker, phone backups, virtual machines, Mail, Messages and more |
| Search | Finds files and apps by name right now, or large items in the last scan |
| Explorer, Large files, Suggestions | Browse the scan; the rulebook explains what each known item is |
| What grew | Compares saved scans and forecasts when the disk would be full |
| Folders | Which folders scans leave out (cloud folders are left out by default) |

### Clean
Every tool here moves items to Holding. The only exceptions are marked.

| Tool | What it does |
|------|--------------|
| Safe clean | A narrow list of caches and logs that apps rebuild on their own |
| Uninstaller | Removes third-party apps together with their files, and finds leftovers of apps already deleted |
| Duplicates / Similar photos / Old files | At least one copy is always kept |
| Old projects | `node_modules`, build output and virtual environments in projects you have not touched for months |
| AI models | Ollama, LM Studio and Hugging Face models. Ollama models are removed with `ollama rm`, which is **permanent** |
| Installers, Screenshots | Installer files, unpacked archives, screen captures |
| iCloud downloads | Removes the local copy of files iCloud reports as uploaded; they stay in iCloud |
| Snapshots | Local Time Machine snapshots. Deleting one is **permanent** |
| Tool commands | Cleanup commands for Homebrew, Docker and npm, only shown for you to copy |

### This Mac
These screens only read. Network check sends a few pings when you press its button.

Why is it slow?, Network check, Health check, Security check (startup items and their signatures),
Browsers & web (extensions, proxy, DNS), Permissions (camera, microphone, screen recording, Full Disk Access,
system extensions), Crashes, Sleep & network (what keeps the Mac awake, why it woke, listening programs),
Backup contents, Spotlight, Activity, App insights (size, last use, Intel-only apps), Memory, Advisor.

## Safety model
- **Scanning only reads.** It never opens file contents. Only the duplicate and similar-photo finders read
  files, to compare them on your Mac.
- **Removing means moving.** Items go to `~/Library/Application Support/StorageLens/Holding` together with a
  record of where they came from. Restore puts them back.
- **Permanent deletion happens only after a confirmation.** That applies in Holding, in Safe clean
  ("Delete these"), for Ollama models and for Time Machine snapshots.
- **A rulebook refuses protected data.** Keychains, SSH keys, photo libraries, mail, iCloud and system files
  are refused, even when they are nested deep inside a folder you selected. Items outside your home folder
  are refused too; the one exception is third-party apps in the Uninstaller.
- **Running apps are protected.** An app's files are not moved while that app is running.
- **Everything is logged.** Every move, restore, deletion and quit request is appended to
  `~/Library/Application Support/StorageLens/history.jsonl` and shown in History.
- **Nothing runs in the background.** StorageLens does not start at login, has no background agent, and
  changes no system settings. The optional menu bar warning only runs while the app is open.

## Setup guide
On first launch a short guide explains what StorageLens does and doesn't do. It then walks you through:
1. **Full Disk Access:** opens the right settings page and checks whether access was granted.
2. **Claude:** finds Claude Code or lets you choose it, shows the install command if it is missing, picks
   the model, and offers a connection test that sends one short sentence and no data about your Mac.
3. **A tour of the tools:** each entry has a "Show me" button that opens that tool.
4. **Options:** the menu bar warning and the update check.

Open it again from **Help > Setup Guide…**, or from **Set up and test…** in the Advisor.

## Privacy
- **Little network use.** The only connections are the pings of Network check, which you start yourself,
  and the update check described below.
- **No logins, tokens or passwords are read.** The keychain is never touched. The Permissions screen opens
  macOS's permission database read-only to list which apps hold which permission.
- **Data stays on your Mac.** The app keeps scans, history and Claude's answers in
  `~/Library/Application Support/StorageLens`, readable only by your account.

### Claude advisor
StorageLens runs your installed Claude Code (`claude -p`) with your subscription login:
- **Before sending:** you see the exact text and choose whether to send it.
- **What is sent:** names, paths and sizes, never file contents. Your home path, account name, e-mail
  addresses, computer name and serial numbers are replaced with placeholders. Protected and excluded items
  are never sent.
- **What Claude can do:** nothing on your Mac. It runs with all tools switched off, in an empty temporary
  folder, without your project settings or MCP servers.
- **API keys:** any `ANTHROPIC_API_KEY` in the environment is removed, so requests use your subscription,
  not billed API access.
- **Which program runs:** only a program named `claude` is ever run.

Advice never changes what the rulebook allows.

### Mac report
**Save a report** on the Overview writes health, speed, crash and search facts to a text file you choose.
It leaves out file names, disk names and the computer's name. Read it before sharing it.

## Command line
The `storagelens` tool is built next to the app and only reads:

```bash
.build/storagelens scan [path]
.build/storagelens classify [path]
.build/storagelens report <health|space|hogs|privacy|crashes|awake|browsers|developer|backup|spotlight|slow|network|savings|attention|export|updates>
.build/storagelens selftest "$(mktemp -d)"
```

`selftest` runs the checks on dummy files inside the folder you give it, and refuses a folder that is not empty. It never touches your own files.

## Project layout
```
Sources/StorageCore/      scanning, rulebook, cleaning, finders, read-only reports (Insights/)
Sources/StorageLensApp/   the SwiftUI app
Sources/storagelens/      command line tool and self-tests
build.sh                  builds with swiftc (Swift Package Manager is not used)
```

## Left out on purpose
These ideas could delete data, break apps or change system settings, so they are not built:

- running `docker system prune` or `brew cleanup` for you
- emptying the Trash or Holding on a schedule
- turning login items on or off
- resetting privacy permissions
- thinning apps or removing language files
- adding Time Machine exclusions
- reindexing Spotlight
- starting at login

## License
MIT, see [LICENSE](LICENSE).
