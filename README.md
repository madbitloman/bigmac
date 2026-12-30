# BigMac

A small, native Mac cleaner with an ad blocker, a network monitor and a security audit. It runs only when you ask it to.

![Overview](docs/overview.png)

- **Native and simple.** Pure SwiftUI with no dependencies: the standard Mac sidebar, controls and Settings window, with each pane laid out as a few plain cards. It has no background daemon, helper or updater.
- **On demand.** Nothing scans, polls or phones home until you click a button.
- **Reversible.** Everything goes to the Trash. System paths and app bundle internals are refused.
- **Local first.** AI triage is optional, opt-in and redacted, and goes to your own AWS account.

## What it does

| | |
|---|---|
| **Overview** | This Mac at a glance (live CPU, memory and disk while the pane is open) and where each tool stands, with its one-click action. |
| **Smart Clean** | App caches, logs, Xcode and simulator junk, npm/pip/gradle/CocoaPods caches, Docker leftovers, the Trash, old downloads and large files. Risky items are marked *review* and never pre-selected. |
| **Duplicates** | Byte-identical files: matched by size, then a 64 KB hash, then a full SHA-256. One copy is always kept. |
| **Apps** | Size, last used and leftover support files. Uninstalls to the Trash. |
| **Ad & Pop-up Blocking** | One switch for BigMac's blocking in Safari: a content blocker (EasyList, EasyPrivacy and built-in pop-up and cookie-notice lists, with element hiding) and one web extension that stops tabs and windows sites open without your click and skips YouTube ads. The same blocker for Chrome, Brave, Edge, Arc and Firefox, with guided install, and an optional system-wide block list in `/etc/hosts` for other apps. Allowed sites are never blocked. |
| **Network** | Who your apps talk to (`lsof`), with risk from the code signature, binary location and port. Take a single snapshot or watch live. |
| **Security audit** | Read-only check for malware footholds: launch agents, cron, shell rc files, unsigned processes, proxy/DNS/root-certificate interception, profiles, remote-access tools, browser and system extensions, privacy grants, and Gatekeeper/SIP/FileVault/firewall posture. Matches known techniques (MITRE ATT&CK). Unwanted launch items can be removed fully: stopped, then moved to the Trash. |
| **Menu bar** | A glance at CPU, memory and disk (sampled only while open), how much BigMac can free, and one-click Run, Scan and Snapshot. |

<p>
  <img src="docs/clean.png" width="49%" alt="Smart Clean">
  <img src="docs/security.png" width="49%" alt="Security audit">
</p>
<p>
  <img src="docs/network.png" width="49%" alt="Network monitor">
</p>
<img src="docs/menubar.png" width="400" alt="Menu bar">

## Install

1. Download `BigMac-<version>-macos.zip` from [Releases](../../releases/latest), unzip it, and move `BigMac.app` to `/Applications`.
2. Open it. The app is signed and notarized by Apple, so macOS opens it without warnings.
3. Optional: for a complete scan, add BigMac in **System Settings → Privacy & Security → Full Disk Access**.

Requires macOS 14 or later.

## Windows (v0.3.3+)

BigMac also includes a native `.NET 9` + Avalonia desktop port for Windows 10/11 (`win-x64` and `win-arm64`) under [`windows/`](windows/BigMac.Windows.sln):

- **Overview, Smart Clean, Duplicates & Apps:** scans `%TEMP%`, `Windows\Temp`, browser caches, npm/pip/NuGet/Cargo/Gradle/Yarn/pnpm, crash dumps, old downloads, large files, byte-identical SHA-256 duplicates, and HKLM/HKCU Uninstall registry entries + AppData leftovers. Every deletion moves reversibly to the Windows Recycle Bin (`SHFileOperationW` `FOF_ALLOWUNDO`); system folders, symlinks/junctions, and UNC/device paths are refused.
- **Ads & Pop-ups + Network & Firewall:** marker-fenced system-wide `%SystemRoot%\System32\drivers\etc\hosts` blocker (SHA-256 verified behind UAC), guided Chrome/Edge/Brave/Vivaldi/Firefox extension install, live TCP/UDP socket risk scoring, and one-click Windows Defender Firewall (`BigMac_Block_*`) IP/CIDR + domain blocking with revert-all.
- **Security & ARTEX Audit:** checks Defender, UAC, Windows Firewall, and SmartScreen posture, Registry `Run`/`RunOnce`, Startup folders, Scheduled Tasks, proxy/PAC & root CA interception, remote access tools/RDP, multi-browser extensions & Native Messaging hosts, ARTEX MCP/credential/prompt-injection exposure, and MITRE ATT&CK rules.

```sh
dotnet test windows/BigMac.Tests/BigMac.Tests.csproj     # unit & invariant tests
dotnet run --project windows/BigMac.App -- --selftest    # quick runtime self-test
dotnet run --project windows/BigMac.App -- --demo        # launch UI with Windows demo data
./scripts/build-windows.sh                               # builds dist/BigMac-<v>-win-{x64,arm64}.zip
```

## Build from source

```sh
scripts/fetch-blocker-sources.sh  # first: sets up the blocking engine (see below)
swift run                         # dev build
./make-app.sh                     # build/BigMac.app; runs the script itself (SIGN_IDENTITY="-" for ad-hoc signing)
swift run BigMac --selftest /tmp/bigmac-test
```

Ad and pop-up blocking is built on a blocking engine kept in a separate repository. `scripts/fetch-blocker-sources.sh` copies what BigMac needs from `$BLOCKER_SOURCE_DIR` (default: `adblocker` next to this checkout): the engine's Swift files, unchanged, into the gitignored `Sources/BigMac/AdBlock/Engine`, next to a link to BigMac's side of it (`Support/BlockerEngine/Included.swift`), and its filter lists, pop-up guard and the guard's test pages into `build/blocker`. It checks every copy and lists its SHA-256 in `build/blocker.sha256`. Run it before `swift build` or `swift run`; until you do, the build stops with a message saying so. Without the engine's source (this repository on its own) the script links `Support/BlockerEngine/NotIncluded.swift` instead: BigMac builds, every other pane works, the Ad & Pop-up Blocking pane says ad blocking isn't included in this build, and `make-app.sh` embeds no Safari extension. Run the script again whenever the engine's source appears, goes or changes. Before pushing, `scripts/check-no-copied-sources.sh` checks that no tracked file is a copy of any version of one of the engine repository's files (`scripts/check-no-copied-sources.sh origin/main..HEAD` checks every commit in a range).

`make-app.sh` also builds the two Safari extensions with `swiftc` (SwiftPM can't build app extensions) and embeds them in `Contents/PlugIns`. A plain `swift run` has no app bundle, so it runs without them.

To notarize, set `NOTARY_PROFILE` (a profile saved with `xcrun notarytool store-credentials`) or `APPLE_ID`, `APPLE_APP_PASSWORD` and `APPLE_TEAM_ID` before running `make-app.sh`.

## Optional AI triage

Both are off until you click them.

**Ask AI** (Security) sends flagged audit items to a model you choose. Turn on the **AI triage** chip to run it after every audit; it stays off until you do. They go under opaque ids, with secrets and your home path removed. A known-technique match can't be lowered by the model. Pick a provider in **Settings → Security Audit**:

| Provider | Setup |
|---|---|
| Amazon Bedrock | Your `aws` CLI profile (`defaults write com.bigmac.app awsProfile <profile>`) |
| Anthropic API | Paste a key; Claude Haiku 5.5 costs well under a cent per audit |
| OpenAI-compatible | Base URL, model id and key: OpenAI, OpenRouter, Groq, or a local Ollama or LM Studio (no key) |

Keys are stored in your Keychain on this Mac only, or read from `ANTHROPIC_API_KEY` / `OPENAI_API_KEY`. An OpenAI-compatible key is saved for the base URL you entered and is only ever sent there, so changing the URL needs its own key; `OPENAI_API_KEY` is only sent to api.openai.com. Requests that carry a key never follow redirects.

**Ask Jev** (Clean, Apps, Network): [TypeSafe Jev](https://docs.typesafe.ai) judges which caches are safe to delete and how suspicious a connection is. Paste a key in Settings, set `TYPESAFE_API_KEY`, or fetch it once from AWS SSM (`defaults write com.bigmac.app typesafeSSMName <parameter>`).

## Ad blocking

The **Ad & Pop-up Blocking** pane has one switch (top right) and one set of categories: ads, trackers, pop-ups, strict pop-up blocking, cookie notices, social widgets and YouTube ads. In Safari they work through two extensions inside BigMac.app. Switch them on once in **Safari → Settings → Extensions**: **BigMac Ad Blocker** (the content blocker) and **BigMac Pop-up and YouTube Blocker** (a web extension; allow it on all websites when Safari asks). The pane shows whether each is on and opens Safari's settings. BigMac's settings reach both through a shared app group. The content blocker only hands Safari a rule list and never sees your pages. Why two and not one: `docs/safari-blocker-design.md`. Versions before this had a third extension, **BigMac YouTube Ad Skipper**; it's now part of the pop-up and YouTube blocker, and BigMac says so once.

**Pop-ups.** The content blocker already stops windows to known pop-up networks and EasyList's pop-up addresses. What it can't stop is a site's own script opening a tab on any click, an invisible link over the whole page, or a page that opens a tab and then turns itself into an ad. The pop-up and YouTube blocker has a small script for that. It runs in each page and lets a new window open only when you pressed a link, button or other control and the window is that control's doing. Sign-in and payment windows (Google, Apple, Microsoft, GitHub, PayPal, Stripe) open from the button you pressed, and links you Cmd-click or middle-click always open. Turn it on in **Safari → Settings → Extensions → BigMac Pop-up and YouTube Blocker**. Safari then asks for permission to **read and change web pages on all websites**: the script has to be in the page to see which clicks you made. It sends nothing anywhere and keeps no history; it only counts how many pop-ups it stopped, for the pane. It follows BigMac's main switch, the **Pop-ups**, **Strict pop-up blocking** and **YouTube ads** switches and your allowed sites. On youtube.com it adds the blocking engine's ad skipper (copied in at build time, like the browser extension) only while YouTube ads is on. When it blocks something it shows a small notice in the corner with **Allow once**, which opens that one window. The notice takes a click only once it has been on screen for half a second, unchanged and uncovered, because it sits inside the page. To always allow pop-ups on a site, use the extension's **toolbar button**. It shows the current site and how many pop-ups were blocked on it in this tab, and has a switch, **Always allow pop-ups on** the site, which adds the site to BigMac's allowed sites (and reloads the page so it applies) or removes it (allowed sites skip all of BigMac's blocking, ads included). Only domain names can be allowed, so a page on an address such as 127.0.0.1 has the switch greyed out. It needs Safari 18; catching a page that turns itself into an ad needs Safari 26.2. `Tests/PopupGuard` has a checklist, for the test pages copied into `build/blocker/popup-guard-fixtures`. The script is the pop-up guard of the blocking engine, copied in unchanged at build time; the self-test checks the copy.

**Chrome, Brave, Edge, Arc and Firefox.** BigMac.app carries the same blocker as a browser extension. It's installed by hand: in the pane's **Browsers** section, **Show Extension in Finder** copies it to `~/Library/Application Support/BigMac/BrowserExtension`, a folder that stays put across BigMac updates, and the pane shows the steps for the browsers on your Mac. In Chrome and other Chromium browsers: open the extensions page, switch on **Developer mode**, click **Load unpacked** and choose that folder (the browser then shows a banner about developer-mode extensions; after a BigMac update, click Show Extension in Finder again and the extension's **Reload**). In Firefox: `about:debugging`, **This Firefox**, **Load Temporary Add-on**, then choose `manifest.json` in that folder; Firefox removes temporary add-ons when it quits, until a version signed by Mozilla is available. The extension keeps its own settings under its toolbar button. Its source isn't in this repository: `scripts/bundle-browser-extension.sh` copies it at build time from `$BLOCKER_EXTENSION_DIR` (default: `WebExtension` in `$BLOCKER_SOURCE_DIR`, see Build from source) into the gitignored `build/BrowserExtension`, with the SHA-256 of every file in `build/BrowserExtension.sha256`, and `make-app.sh` checks the copy inside the app against that list. Without the source, the app is built without the extension and says so. `Tests/BrowserExtension` loads the built copy into Chromium.

**System-wide** adds about 78,000 ad and tracker servers to `/etc/hosts`, behind one admin prompt. BigMac edits only its own marked section and writes only `0.0.0.0 <name>` lines. Root checks the SHA-256 of the block BigMac prepared before installing it. Turning it off removes the section and leaves the rest of the file as it was. It blocks whole servers, not page elements. Browsers using their own secure DNS, and some VPNs, bypass it.

Refresh the lists with `scripts/hosts-blocklist.py` (system-wide). The Safari lists (copied into `build/blocker/Filters` at build time) are EasyList and EasyPrivacy converted to Safari's rule format and checked with WebKit's compiler.

Block lists: [EasyList and EasyPrivacy](https://easylist.to/) (GPLv3 or CC BY-SA 3.0), [StevenBlack hosts](https://github.com/StevenBlack/hosts) (MIT).

## Limits

- Without root, Network sees only your own user's processes.
- System-wide profiles and background-task items need admin; the audit tells you the command to run.
- APFS clones can make duplicate savings look bigger than they are.

Screenshots are rendered from made-up data (`swift run BigMac --snapshot <dir> demo`).

## License

[MIT](LICENSE). The bundled block lists keep their own licences (see Ad blocking).
