<p align="center"><img src="docs/icon.png" width="128" alt="SessionDock icon"></p>

# SessionDock

SessionDock is a Mac app that shows your Claude Code sessions in one window. Pick a session and press Resume to open it in Terminal in the folder where you left it.

I built it because my sessions were spread across several folders and more than one Claude account. Finding the right one meant guessing which folder to `cd` into before running `claude --resume`.

<p align="center">
  <a href="https://github.com/ChakriOriginals/SessionDock/raw/main/docs/demo.mp4">
    <img src="docs/demo.gif" width="720" alt="SessionDock in 21 seconds: see every Claude Code session in one window, search for one, and press Resume to open it in the right folder">
  </a>
</p>

## What it does

- Lists every session Claude Code has saved, with its title, folder, git branch, message count and last activity.
- Searches titles, folders, first prompts, and your own tags and notes.
- Resumes a session in Terminal or iTerm2, in its original folder.
- Marks currently open sessions with a green dot and updates the list automatically.
- Lets you pin, rename, tag, archive and add notes to a session.
- Puts your five most recent sessions in the menu bar.
- Handles more than one Claude account, if you use a separate config folder for each.

The app makes no network requests and only reads Claude's files. Your pins, names and notes are kept in its own database in `~/Library/Application Support/SessionDock`.

## Install

You need:

- macOS 14 or later
- [Claude Code](https://code.claude.com/docs)
- Xcode 16 or later, from the App Store. The Command Line Tools alone may not be enough because SwiftUI needs a compiler plugin that comes with Xcode.

Then build it:

```bash
git clone https://github.com/ChakriOriginals/SessionDock.git
cd SessionDock
make app
open dist/SessionDock.app
```

To keep it, drag `dist/SessionDock.app` into your Applications folder.

If the build complains about a missing macro or plugin, your Mac is probably using the Command Line Tools instead of Xcode. This switches it over:

```bash
sudo xcode-select -s /Applications/Xcode.app
```

The first time you resume a session, macOS asks whether SessionDock may control Terminal. Click **Allow**. If you clicked Don't Allow by mistake, turn it on in System Settings > Privacy & Security > Automation. macOS may ask again after you rebuild the app.

## Using it

Double-click a session to resume it, or select it and press ⌘↩. Press ⌘N to start a new session in a folder you choose.

If a session's folder has been moved or deleted, the session gets a yellow triangle and won't start. Choose **Locate Folder…** to show SessionDock where the folder is now. If a session is already open, the app asks before opening it a second time, because two copies can mix up the conversation.

A red bubble means the server rejected the conversation, often because of a file in it, so new messages will fail too. Resume the session, press Esc twice in Claude Code and go back to before the error started.

Sessions from the Claude desktop app and from `claude -p` are listed too. The filter button in the toolbar hides them.

## More than one account

You can skip this if you only use `claude`.

SessionDock starts with one profile: the `claude` command and the `~/.claude` folder. To add another account, give it its own command and config folder, for example in `~/.zshrc`:

```zsh
claude-work() { CLAUDE_CONFIG_DIR="$HOME/.claude-work" claude "$@" }
```

Then open Settings > Profiles, click **Add Profile**, and enter `claude-work` and `~/.claude-work`.

The profile also has a field called **Models only this command runs**. Fill it in if the command uses models that aren't from Anthropic. SessionDock uses the list to identify sessions that the command saved in `~/.claude` and resume them with the right command. If it finds a model that no profile lists, it warns you before resuming.

## Good to know

- Claude Code deletes old sessions after 30 days by default. You can change that with `cleanupPeriodDays` in Claude's `settings.json`. SessionDock can't bring back a deleted session.
- Cowork sessions from the Claude desktop app aren't listed.
- iTerm2 support is written but hasn't been tested on a real install yet. Other terminals aren't supported.
- Anthropic doesn't document the session file format. If it changes, some titles or counts may be wrong until the app is updated.

## Development

`swift test` runs the tests. The code is in `Sources/SessionDock`, and [GRDB](https://github.com/groue/GRDB.swift) is the only dependency.

SessionDock is an independent project and isn't affiliated with Anthropic. It's released under the [MIT License](LICENSE).
