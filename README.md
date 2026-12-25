<img src="docs/img/icon.png" width="72" alt="">

# Tab Watch for Claude

A free Mac app that shows what every Claude session is using: memory, CPU and GPU, with its tabs, hidden browsers and servers. You can turn off just the ones you don't need.

**[Download for Mac](https://github.com/Aimen-Khalid/tab-watch/releases/latest/download/Tab-Watch.zip)** · [Website](https://aimenkhalid.com/tabwatch/) · macOS 14 or newer

![Tab Watch showing sessions with their browsers, tabs and servers](docs/img/sessions.png)

*The sessions in these pictures are made up.*

**[Watch the demo](https://aimenkhalid.com/tabwatch/#demo)** (6 minutes, with sound)

## Why it helps when you run several sessions

Claude sessions open browsers to test and photograph pages. Many are hidden, and some stay open after the work is done. With a few sessions running, your Mac gets hot and slow, and Activity Monitor only shows a long list of "Claude Helper" and "Google Chrome".

You don't have to restart, which would stop every session in the middle of its work: Tab Watch shows exactly what is using your Mac, and shuts down just that part.

Tab Watch tells you:

- **Which session** a browser, tab or server belongs to.
- **Which port each dev server is on**, with a link to open it.
- **Whether that session is still working**, so you know if it is safe to turn something off.
- **What is making the fan run**, in one sentence.
- **What was left behind** by sessions that finished hours ago.

## Features

### See what is running

- **By session or individually.** One card for each session, or everything in one list with coloured session names.
- **Sort by memory, CPU or GPU.**
- **Your whole Mac at the top.** What Claude uses, what everything else uses, and what is left. It also shows macOS's own memory pressure.
- **A sign when the fan runs.** It turns orange or red at the top of the window and in the menu bar, with the speed and the reason.
- **Working hard now.** The busiest programs, averaged over the last minute, including ones outside Claude.
- **Show.** Watch a hidden browser live. You can only look, so you can't disturb it. [Which browsers can be shown](#showing-hidden-browsers)
- **Jump to a session** in Claude by clicking its name.

### Never lose a dev server link

Every session starts its own dev server on its own port, and the link gets lost in the chat. Tab Watch lists them under each session's name:

- **Click an address** to open it.
- **See how many are running**, and whether anything is connected.
- **Turn off** the ones you no longer need.

### Turn things off

- **Turn off** one tab, hidden browser or server. If its session is working, you are warned first.
- **Turn off everything idle.** You see the list first, and working sessions are left alone.
- **Free memory.** Closes an idle session's program and keeps the conversation. Send a message to carry on. A timer or repeating task set inside that session will stop.
- **Keep.** Pin anything that should never be cleaned up.
- **Automatic cleanup.** Off until you turn it on. You choose how long something must be idle.
- **Other apps** are asked to quit the normal way, so they can offer to save. macOS and security software have no off button.

### Get told in time

- An alert when macOS is really short of memory, not at some fixed number.
- An alert when something has been busy for 10 minutes while its session is idle.
- Claude's memory in the menu bar.

### Look back

- **History.** One reading a minute, kept for 30 days: CPU, GPU, fan speed, and memory by session.
- **Report for IT.** A one-page PDF about how much CPU your company's security software uses. It leaves out your session and project names.
- **Save data** as a spreadsheet file.

## Install

1. [Download](https://github.com/Aimen-Khalid/tab-watch/releases/latest/download/Tab-Watch.zip) and unzip it, then move **Tab Watch** to Applications.
2. Open it. macOS says it could not verify the app, because it is not signed with a paid Apple developer account. Click **Done**.
3. Go to **System Settings › Privacy & Security**, scroll down, and click **Open Anyway** beside Tab Watch. You do this once.

On a work Mac, your IT team may need to allow it.

### Build it yourself

You need Apple's command line tools (`xcode-select --install`).

```bash
git clone https://github.com/Aimen-Khalid/tab-watch.git
cd tab-watch
./build.sh
```

This makes `Tab Watch.app` in the same folder. An app you build yourself opens without the approval step.

## Showing hidden browsers

**Show** works for Chrome started with remote debugging. With Playwright or Puppeteer, add one argument:

```js
const browser = await chromium.launch({ channel: 'chrome', args: ['--remote-debugging-port=0'] })
```

The port is only open on your own Mac. While it is open, other programs on your Mac could control that browser too, so use it for test browsers, not ones signed in to your accounts.

## Privacy

Tab Watch sends nothing anywhere. It has no account and no tracking. It reads:

- the list of running programs and what they use
- the session names and browser steps Claude writes in `~/.claude`, `~/Library/Application Support/Claude` and `~/Library/Logs/Claude`

History is kept in `~/Library/Application Support/Tab Watch`.

## Good to know

- **Some matches are guesses.** Hidden browsers and servers carry their session's id, so those are exact. Tabs in Claude's own browser pane are matched by time, and marked "Best guess" when it isn't certain.
- **Graphics memory is shared** by all of Claude's tabs, so it is shown as one total.
- **A Claude update can break it**, because it relies on how Claude keeps its own records. Please [open an issue](https://github.com/Aimen-Khalid/tab-watch/issues) if that happens.
- **Tested on** macOS 27 with an Apple chip. The download also contains an Intel version, which is untested.
- **Other coding agents**, such as Codex, are not matched to sessions yet. Their programs appear under "Outside Claude".

## Not an official app

Tab Watch is an independent project. It is not made, approved or supported by Anthropic. Claude is a trademark of Anthropic.

## License

[MIT](LICENSE). You can use, change and share it, as long as you keep the copyright notice.
