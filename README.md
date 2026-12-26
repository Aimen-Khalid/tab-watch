<img src="docs/img/icon.png" width="72" alt="">

# Tabs & Trees

A free Mac app for people who run several Claude and Codex sessions. It shows what each one is using, with its browser tabs, hidden browsers and servers, and every git worktree they made. Turn off or delete just what you don't need, without losing work.

**[Download for Mac](https://github.com/Aimen-Khalid/tabs-and-trees/releases/latest/download/Tabs-and-Trees.zip)** · [Website](https://aimenkhalid.com/tabs-and-trees/) · macOS 14 or newer

![Tabs & Trees showing sessions with their browsers, tabs and servers](docs/img/sessions.png)

*The sessions in these pictures are made up. If you only use one of the two, you only see that one.*

**[Watch the demo](https://aimenkhalid.com/tabs-and-trees/#demo)** (6 minutes, with sound, recorded before Codex was added)

*It was called Tab Watch until version 1.2.*

## Why it helps when you run several sessions

Claude and Codex sessions open browsers to test and photograph pages. Many are hidden, and some stay open after the work is done. With a few sessions running, your Mac gets hot and slow, and Activity Monitor only shows a long list of "Claude Helper" and "Google Chrome".

You don't have to restart, which would stop every session in the middle of its work: Tabs & Trees shows exactly what is using your Mac, and shuts down just that part.

Tabs & Trees tells you:

- **Which session** a browser, tab or server belongs to.
- **Which branch it is working on**, and in which worktree.
- **Which port each dev server is on**, with a link to open it.
- **Whether that session is still working**, so you know if it is safe to turn something off.
- **What is making the fan run**, in one sentence.
- **Which worktrees nobody uses any more**, how much room they take, and whether the work in them is safe.
- **What was left behind** by sessions that finished hours ago.

## Features

### See what is running

- **By session or individually.** One card for each session, or everything in one list with coloured session names.
- **Claude, Codex or both.** Choose whose sessions you see.
- **Sort by memory, CPU or GPU.**
- **Your whole Mac at the top.** What Claude uses, what Codex uses, what everything else uses, and what is left. It also shows macOS's own memory pressure.
- **A sign when the fan runs.** It turns orange or red at the top of the window and in the menu bar, with the speed and the reason.
- **Working hard now.** The busiest programs, averaged over the last minute, including ones outside Claude and Codex.
- **Show.** Watch a hidden browser live. You can only look, so you can't disturb it. [Which browsers can be shown](#showing-hidden-browsers)
- **Branch and worktree.** Each session shows its git branch, its commits and its uncommitted changes. When it works in a worktree of its own, click the path to open it in Finder, or copy it.
- **Jump to a session** in Claude or Codex by clicking its name.

### Never lose a dev server link

Every session starts its own dev server on its own port, and the link gets lost in the chat. Tabs & Trees lists them under each session's name:

- **Click an address** to open it.
- **See how many are running**, and whether anything is connected.
- **Turn off** the ones you no longer need.

### Turn things off

- **Turn off** one tab, hidden browser or server. If its session is working, you are warned first.
- **Turn off all.** Closes everything one session started, for when you are done with it. The conversation is kept.
- **Turn off everything idle.** You see the list first, grouped by session, and working sessions are left alone.
- **Free memory.** Closes an idle Claude session's program and keeps the conversation. Send a message to carry on. A timer or repeating task set inside that session will stop.
- **Quit Codex.** The Codex app runs all of its sessions in one program, so its memory is freed for all of them together.
- **Keep.** Pin anything that should never be cleaned up.
- **Automatic cleanup.** Off until you turn it on. You choose how long something must be idle.
- **Other apps** are asked to quit the normal way, so they can offer to save. macOS and security software have no off button.

### Look after your worktrees

Choose the folders where you keep your projects. The Worktrees tab lists every worktree in them:

- **Who uses it.** The Claude and Codex sessions that worked in it, and whether they are working now, open but idle, or not running. Filter by any of these, or by the ones no session uses.
- **Where the work is.** How many changes are not committed, and how many commits are only on this Mac, pushed to their own branch, in another branch, or already in main.
- **How much room it takes.** A bar shows your whole disk: what the worktrees take, what everything else takes, and what is free. It warns you when the disk is nearly full.

**Delete worktree** removes the folder and keeps the branch with its commits. Before anything happens it tells you what you would lose, file by file, or that you lose nothing.

- **Save first, then delete** commits what is left, pushes the branch, and deletes the worktree only when both have worked. It never overwrites somebody else's work on the branch, and stops when a file looks like it holds a password or key.
- **Delete all unused** takes only worktrees that no session uses and that hold nothing unsaved.
- Deleted worktrees go to the **Trash**, so you can still get files back until you empty it.

### Get told in time

- An alert when macOS is really short of memory, not at some fixed number.
- An alert when something has been busy for 10 minutes while its session is idle.
- Memory in the menu bar.

### Look back

- **History.** One reading a minute, kept for 30 days: CPU, GPU, fan speed, and memory by session, with Claude and Codex apart.
- **Report for IT.** A one-page PDF about how much CPU your company's security software uses. It leaves out your session and project names.
- **Save data** as a spreadsheet file.

## Install

1. [Download](https://github.com/Aimen-Khalid/tabs-and-trees/releases/latest/download/Tabs-and-Trees.zip) and unzip it, then move **Tabs & Trees** to Applications.
2. Open it. macOS says it could not verify the app, because it is not signed with a paid Apple developer account. Click **Done**.
3. Go to **System Settings › Privacy & Security**, scroll down, and click **Open Anyway** beside Tabs & Trees. You do this once.

On a work Mac, your IT team may need to allow it.

### Build it yourself

You need Apple's command line tools (`xcode-select --install`).

```bash
git clone https://github.com/Aimen-Khalid/tabs-and-trees.git
cd tabs-and-trees
./build.sh
```

This makes `Tabs & Trees.app` in the same folder. An app you build yourself opens without the approval step.

## Showing hidden browsers

**Show** works for Chrome started with remote debugging. With Playwright or Puppeteer, add one argument:

```js
const browser = await chromium.launch({ channel: 'chrome', args: ['--remote-debugging-port=0'] })
```

The port is only open on your own Mac. While it is open, other programs on your Mac could control that browser too, so use it for test browsers, not ones signed in to your accounts.

## Privacy

Tabs & Trees sends nothing anywhere. It has no account and no tracking. It reads:

- the list of running programs and what they use
- the session names and browser steps Claude writes in `~/.claude`, `~/Library/Application Support/Claude` and `~/Library/Logs/Claude`
- the session names, the start and end of each task, and the browser steps Codex writes in `~/.codex` and `~/Library/Logs/com.openai.codex`
- the branch, commits and changes of the project a session works in, and of the folders you choose for the Worktrees tab. It uses the git on your Mac. If a project is in Documents, Downloads or on the Desktop, macOS asks you once if Tabs & Trees may look there. If you say no, everything else still works.

History is kept in `~/Library/Application Support/Tabs & Trees`.

## Good to know

- **Some matches are guesses.** Hidden browsers and servers carry their session's id, so those are exact. Tabs in Claude's own browser pane are matched by time, and marked "Best guess" when it isn't certain.
- **Tabs in Codex's own browser** are listed only when Codex's log clearly shows which one it is. Others are counted under "Codex app", so its own windows can never be closed by mistake.
- **Turn off all in a working Codex session** closes what it started, but cannot stop Codex itself. Stop it in Codex first, or it may start things again.
- **Merged or not** is compared with what your Mac last heard from GitHub, so a merge made there a moment ago may not show yet.
- **A session counts as using a worktree until you archive it** in Claude, also when it is not running.
- **Graphics memory is shared** by all of Claude's tabs, so it is shown as one total.
- **A Claude or Codex update can break it**, because it relies on how they keep their own records. Please [open an issue](https://github.com/Aimen-Khalid/tabs-and-trees/issues) if that happens.
- **Tested on** macOS 27 with an Apple chip, with the Claude and Codex desktop apps. Codex started in a terminal is supported but untested. The download also contains an Intel version, which is untested.
- **Other coding agents** are not matched to sessions yet. Their programs appear in the "Outside" section.

## Not an official app

Tabs & Trees is an independent project. It is not made, approved or supported by Anthropic or OpenAI. Claude is a trademark of Anthropic. Codex and ChatGPT are trademarks of OpenAI.

## License

[MIT](LICENSE). You can use, change and share it, as long as you keep the copyright notice.
