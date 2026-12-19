# GripHub changelog

Every change GripHub users can notice, newest first. Each version is split into:

- **New**: features that were not there before.
- **Improved**: features that already existed and are now better, faster, or clearer.
- **Fixed**: something that was wrong or failed.
- **Security**: protection for your data, accounts, and server.

Versions that only carry maintenance (tests, build work) say so.

---

## Unreleased

### Improved
- **Open-source licenses page in Settings → About.** Shows the licenses of the Flutter packages in use, plus credits for the runtime bundled with the app: pi, the Termux packages, Flutter/Dart, the Geist font, Lucide, Simple Icons, and the Storyset illustrations.
- **The privacy policy mentions the update check.** GitHub builds ask GitHub's public releases API at startup, every few hours, and when you tap Check for updates; only the app version is sent, never chats, files, or accounts. Google Play builds do not check.

---

## v1.0.137 (8 November 2026)

### New
- **Smart Router: "Automatic (Smart)" in the model picker.** A chat using it picks the cheapest model that can handle each message, based on GripHub Router's data about each model's current abilities and price.
  - Attached pictures only go to models that can read pictures; Coding chats only to models that can use tools.
  - If a reply fails, is cut off, or you say it is wrong, the next message moves up to a stronger model.
  - The model that actually answered is still shown, with a small ✦ marking that it was chosen automatically.
  - Every decision is recorded with its reason and estimated cost: Usage → This chat → Smart Router decisions.
  - Picking a model yourself stops the automatic choice for that chat. It can be turned off, and models can be excluded, in Settings → Smart Router.
- **Vision translator: send pictures to a model that cannot see.** A vision model reads the picture into text (its contents, every word exactly as written, its layout), then the chat model answers from that, without switching models.
  - Under the answer it says "Picture read by …" with the cost; that cost is also counted in Usage and the daily budget.
  - Follow-up questions about details in the picture are answered with a focused reading, not by reading the whole picture again.
  - The original picture stays in the chat. The chat model is never sent the picture itself.
  - Settings → Vision translator: Automatic, Ask first (once per chat), or Off; pick the translator yourself and the approved models.
  - If a reading fails, the message is not sent and you are told why, with an offer to switch models.
- **Read another chat while the agent works.** Opening another chat no longer asks "Stop & switch": the agent's work keeps running, and the chat you open is read-only.
  - A pill at the top shows the chat where the agent is working (with the number of approvals waiting); tap it to go back there, with the reply still streaming.
  - The composer in other chats is locked with an explanation; each chat's draft is still kept.
  - As soon as the agent finishes, the chat you are reading can be used, and the chat list marks the finished chat.
  - Editing or forking a message in the working chat still asks first, because both really must stop the agent.
- **Self-verification: coding tasks finish with evidence, not a claim.** After the agent changes files, the app itself runs the project's tests (npm test, flutter test, gradle, cargo, go, pytest, make, or your own command) before the agent may close the task.
  - The result appears in the chat as an evidence block: command, pass or fail, the end of the output, duration, and the full output when tapped.
  - If it fails, the agent fixes it (at most 3 rounds, adjustable) and each round is checked again. Changing or skipping tests to make them pass is not accepted. If it still fails, the agent reports that as it is.
  - A project with no tests is stated plainly: "there is no test to run".
  - The check command asks for approval like any other command. Set it in Settings → Self-verification, and per-project commands in the project tools.
- **Agent memory: no need to repeat context in a new chat.** The agent carries short facts about you (global memory) and about the project (project memory) into every new chat.
  - The agent can only propose: an "Remember this?" card with Save, Edit, or Reject. Nothing is stored without your approval, unless you write "remember this: …" yourself.
  - A new fact that contradicts an old one replaces it (the trace is still kept), so there are never two conflicting facts.
  - Passwords, API keys, and tokens are always refused with the reason; so are file contents and chat copies.
  - Settings → Agent memory and project tools → Agent memory for the project: see, edit, delete one at a time or all at once. What is deleted is really gone.
  - Usage → This chat → What the agent remembers: exactly what this chat started with.
  - Memory is stored on the phone or server where the agent runs, and does not move when the mode changes.
- **Ask GripHub from any app: the floating panel.**
  - Select text in any app → "Ask GripHub": a half-screen panel opens with that text, plus one-tap Explain, Summarize, Translate, and Reply. If the app allows it, the translation or reply can replace the original text directly.
  - Share text, a link, or one picture to GripHub: it opens in the panel over the app you are using. Several files at once still go into the app as usual.
  - The panel is the same chat as in the app: "Open in the app" continues it there. The panel is for ordinary chats only; approvals and project tools are handed to the app with one tap.
  - Shrink the panel into a bubble at the screen's edge (drag it down to dismiss it); while the bubble is there, its notification is too.
  - The "Display over other apps" permission is asked only when you turn the panel on (Settings → Floating panel), with an explanation. Without it, all those entry points open the app.
  - Scan a document from the + menu (in the app and the panel): a photo of a page or receipt is read into text by a vision model through GripHub Router, then put into the composer. The photo is deleted right after it is read.
- **Two new home-screen widgets.**
  - **Quick Ask** (4×1, can shrink to 2×1): a row like the composer with the active model's name. Tap to open the floating panel (or a new chat in the app if the panel is not allowed), the microphone to speak right away, the model logo to open the model picker. A widget cannot be typed into, and does not pretend it can.
  - **Agent Status** (4×2, can grow to 4×4): remaining credits and the active model, then what is running: the chat the agent is working on, background jobs, subagents, and the next scheduled task. Tap a row to go straight there. A red badge appears only when an approval is waiting. When nothing is running: "Nothing is running" with the next scheduled task.
  - The contents follow the app's state as it changes, without polling; they follow the app's light or dark theme. Tapping a widget only opens; it never runs anything.
  - The old widgets (New chat and Voice) are still there.
- **Screen companion: GripHub sees your screen and guides you step by step in other apps.**
  - Start it from the floating panel or Settings → Screen companion. Android asks for your permission every time it starts and shows its own indicator; a Stop button is always in the panel and the notification.
  - The screen is captured only when a step needs it (one picture, not a recording), sent to GripHub Router for that step only, and never stored in the chat, memory, or any file.
  - The agent explains one step and highlights the element it means; tap "Done" for the next step. The agent never taps, swipes, or types for you.
  - Optional: turn on "GripHub Screen Companion" in Android accessibility settings so the highlight lands more precisely (read-only, no password fields; explained first in the app).
  - Banking apps' screens and password fields cannot be seen; the agent says so instead of guessing.

## v1.0.133 (5 November 2026)

### New
- **Settings → Model status.** Two tabs with figures from GripHub Router, not estimates:
  - **Status**: which models are working now. Each model has a status (Working, Slow or failing, Down, Quiet), a success percentage, and a row of time bars showing when it failed. Tap a model for its waiting time, speed, and why it failed. Failing models that are in use are on top; models not in use are hidden until asked for.
  - **Ranking**: which models are used the most (24 hours, 7, 14, 30 days, or all time), with their share. This says how popular a model is, not how good it is.
  - The figures belong to everyone using the router, not only you. Status uses the stored GripHub key; ranking needs no key.
  - If the router cannot be reached, the last copy still shows, saying when it is from.

### Improved
- **Models now have their maker's logo.** In the model list, the model picker in chat, Usage, and the Model status screen: Claude, GPT, Gemini, DeepSeek, GLM, Kimi, MiniMax, Qwen, Grok, plus Muse (Meta) and Hy (Tencent). Before, every GripHub model used the same icon, or no icon at all.

## v1.0.131 (3 November 2026)

### New
- **The + button opens two choices: Chat and Coding.**
  - **Chat** starts an ordinary conversation right away, without choosing a folder. **Coding** opens the sheet to pick a project, as before.
  - The + button turns into a cross, the page behind dims, and the choices appear one after the other from the button. Back or a tap outside closes the menu first.
  - With **Reduce motion** on, the choices appear without moving.

### Improved
- **The coding chat sheet is simpler.** It now only has the folder and project choices, because **Chat** is already in the + menu.

## v1.0.128 (3 November 2026)

### New
- **Ordinary chats, separate from coding chats.** Tap +, then choose **Chat** to ask a question, find news, or get help writing, like ChatGPT on the web.
  - The agent in this chat only has web search, page reading, attachment reading, and the image maker (when on). No terminal, project files, todos, or subagents, so an ordinary question no longer triggers many tools.
  - One answer uses a few searches at most. Past that, the agent is asked to answer from what it already has.
  - Answers that use the web name their sources. A search appears as one sentence, for example "Searching the web …", and can be tapped for details.
  - Coding chats stay as before, under **Coding** in the new chat sheet.
- **The chat list can be filtered** All / Chat / Coding. The filter appears as soon as you have an ordinary chat.

## v1.0.126 (3 November 2026)

### New
- **The agent can make images right in the chat.** Just ask, for example "make a coffee-shop logo, 2 variations", with any chat model.
  - By default the cheapest image model is used at the current rate, promos included. If you name a model, that one is used.
  - The result is a real image, not SVG, saved in the project's `.images` folder. That folder does not go into git.
- **A living image card.**
  - While the image is made, its box shimmers at the final size. When it is ready, the images appear smoothly one by one.
  - Tap for full screen. Long-press to save to the phone, share, copy the path, or copy the prompt.
- **Settings → Images**, with its own limits:
  - how many credits it may use without asking (default 10);
  - how many images per request (default 4);
  - the daily image limit (default 50 credits);
  - what happens past the limit: ask first, use the cheapest model, or refuse.

  Today's image usage is shown there too.
- **A "Make this image?" card** appears when a request is past the limit. It shows the model, the number of images, and the estimated credits. Deliberately with no Always button, and Skip-all-permissions mode does not skip it either.
- **The changelog inside the app.** Open it from Settings → About → Changelog, or the "See changelog" button in the update sheet.
  - The version is picked from a row of buttons at the top that scrolls. Under it is one card with what is new, improved, fixed, and any security notes in that version.
  - The screen opens on the version installed on the phone, marked "Your version".
  - It opens without internet.
- **Settings → Appearance → Reduce motion.** When on, screens and sheets appear without movement. On phones with little memory this setting turns on automatically, and can still be turned off.

### Improved
- **Screen transitions are fuller.**
  - A new screen slides in from the right across the screen while appearing (250 ms), while the screen under it slides fully to the left.
  - Back is the reverse, without fading: the screen leaves whole to the right, the previous one comes from the left.
  - Android's back gesture is unchanged, and switching tabs on Home now only fades.
- **Back closes the top layer first.** The order: the "/" and "@" suggestions above the composer (what you typed stays), then the search field in the editor, then a fully pulled-up sheet (back to its first height first). Only after that does the screen close.
- **Bottom sheets move with a spring, without bouncing.**
  - A light flick down is enough to close. If released slowly, the sheet stops at the nearest position.
  - Lists inside the sheet scroll to the top first before the sheet follows down.
  - The sheet's top corners become square when the sheet fills the screen.
- **Server automatic backup downloads only what changed.**
  - Each file is stored separately and encrypted. The next backup only brings new or changed files to the phone, not the whole backup again (before, tens of MB every hour).
  - Files with the same contents are stored only once.
  - An interrupted download resumes from the last point.
  - The backup card shows how much was downloaded, for example "downloaded 182 KB, only what changed".
  - Old backups can still be restored.
- **Anthropic and OpenAI models on GripHub Router are called in their native format**, still through the router and the same GripHub key. As a result, each model's special features (for example how it thinks) are read in full.
- **Images count toward the account's daily limit**, both those the agent makes and those from the Make image screen.

### Fixed
- **Links in chat now open the address they show.** Invisible characters in the address, such as a zero-width space, are removed. Before, they could make a link open another page while the text looked the same.
- **Failed images now say their status clearly**: not charged, or possibly still charged (check Usage before trying again). No silent automatic retry that adds cost.

### Security
- **Restoring a backup is safer.** Each part of the backup is checked for integrity before anything is written to the phone, and no unencrypted copy is left on disk.
- **File names in a server backup do not leak their contents.** Without the backup key, a file's contents cannot be guessed from its name.

## v1.0.119 (1 November 2026)

### Improved
- **Edit & resend a message now asks first.** Before, every message after it left the chat and was forgotten by the agent, with no question and no undo.
- **The first subagent in every chat asks for approval**, following the approval mode in effect. Its card shows the task and the subagent's profile.
- **A daily-limit offer after the first GripHub key is saved**: 10, 25, 50, or 100 credits (with their rupiah value), or no limit. The Usage & budget row in Settings now says clearly when there is no limit yet.

## v1.0.117 (1 November 2026)

### Security
- **The agent cannot write outside the project folder without approval.** Paths starting with `@`, `file://`, and the like are closed.
- **Git in the project folder no longer runs programs from the repo's configuration.**
- **Commands inside the box cannot overwrite server files** (for example `authorized_keys`) through a planted symlink.
- **The agent's web page fetching does not reach private addresses**, the local network, or cloud metadata, including through redirects.
- **Review & commit has a checkbox per file.** A commit only includes the checked files, so `.env` does not come along by accident.

### Improved
- **Subagent details look like a chat**: thinking, text between steps, tools, and queued messages, in order and following the latest step. File writes appear line by line as they happen, and a subagent can be shared as Markdown.
- **Performance**: a streaming answer does not get heavier as it grows, a diff of thousands of lines opens at once, and the chat list stays light even with hundreds of chats.
- **Accessibility**: animations follow the system's "remove animations" setting, and screen readers read the agent's work and tool status.
- **An agent stuck in a loop is stopped automatically** after two minutes, then the service is restored.

### Fixed
- **Accounts and settings can no longer disappear when storage is cut off.** This covers logins, SSH hosts, MCP, schedules, and sync, which are now written whole or not at all.
- **An approval answered while the server link is down is no longer lost**; its card goes back to the queue.
- **Failures of the Stop button, Plan mode, and thinking level are now reported**, not silent.
- **A mistyped GripHub key reads as "wrong key"**, not a raw HTTP reply.
- **Server automatic backups no longer grow.** Dot-prefixed folders (for example `.toolchains`) and build output folders are left out.

## v1.0.111 (31 October 2026)

### New
- **Automatic backup on the phone.** Saved to `Download/GripHub` without an API key, and protected by a recovery code you can write down.

### Improved
- **Signing in to GitHub with a code is now awaited by the agent**, not the app. It no longer fails just because the app was closed, the screen was left, or Cancel was pressed.
- **The Accounts screen says which agent an account belongs to.** The phone agent and the server agent keep their own accounts.

### Fixed
- **Page and dev-server previews on the phone can open.** Previews to `127.0.0.1` or `localhost` are no longer refused by Android.
- **Server mode: a stuck box is refused in about 30 seconds** with a clear message instead of hanging. This happens when the container says "Running" but does not answer.

## v1.0.109 (31 October 2026)

### Improved
- **The context summary limit follows the model.** The default is 65% of the context window of the model in use (minimum 300 thousand tokens), no longer one number for every model. It can still be changed in Settings → Usage.

## v1.0.105 (31 October 2026)

- Maintenance release; no user-visible changes.

## v1.0.100 (31 October 2026)

### New
- **Tasks → Background work.** Shows background work from every chat with its duration and a Stop button. At most 6 background jobs run at once.
- **Server guide**: a new entry for a command that hangs while the box is on, with steps to stop or turn off the box.

### Improved
- **The "Context summarized" row shows the summary's cost** (for example ~0.42 credits). Older turns that were already summarized can be read again through "Read earlier turns".
- **Accounts → GitHub is honest about signing in with a code.** If the Client ID is not filled in, it says that way cannot be used and signing in through the browser is better.
- **The finish animation (green tick)** now changes colour first, then moves.

### Fixed
- **A failed summary is not retried every turn** until the daily budget is gone. A summary is retried only after the chat grows by a quarter, and stops after three failures.
- **Server mode: the open chat is opened again after the server agent restarts**, not switched to an empty chat.
- **A subagent waiting for approval stops waiting when its time limit ends**, and deleting a chat also stops its subagents.

## v1.0.94 (31 October 2026)

### Fixed
- **The offline queue no longer sends the same message twice**, and a new message cannot cut in front of the queue.
- **A chat rebuilt because of a settings change stays in its folder**; before, it could be thrown out of the folder.
- **`@` mentions work without ripgrep too.** File browsing now reads `.gitignore`.

## v1.0.92 (31 October 2026)

- Maintenance release; no user-visible changes.

## v1.0.90 (31 October 2026)

### New
- **Type `@` in the chat composer to pick a project file.** The file list appears as you type, and the path goes straight into the message.
- **Share a chat from the Project menu**: as text or a Markdown file, copied, or saved to Download. It contains the messages, the agent's answers, and the tools used.
- **Review & commit.** After the agent finishes and files have changed, the chat offers one screen with:
  - every changed file with its diff;
  - an editable commit message;
  - Commit and Commit and push buttons;
  - a choice to discard the changes.

  This screen is also in the Project menu.
- **Server mode: a message sent while the link is down is kept** and sent automatically in order once connected again. The message stays even if the app is closed. If the server refuses it, the reason is shown with a Send again button.

### Improved
- **The edit/write approval card shows the change** (lines added and removed) before you allow it. A long change can be opened in full on its own page, including for a subagent's approval.
- **Files can be sorted** (name, last edited, largest, type) and filtered by file type with chips.

### Fixed
- **The Reject, Always, and Allow buttons are no longer cut off** on narrow screens with large text.

## v1.0.85 (31 October 2026)

### Improved
- **Error messages are rewritten in plain language.** When the connection drops or takes too long, the app says what to do, and technical text is no longer shown. Full-screen errors (Usage, Box, Templates) have a Try again button.
- **Easier to touch and read:**
  - small buttons in the composer, the home header, segment choices, and Make image chips have 48 dp touch areas;
  - screen readers name every switch and say "Done" or "Failed" from its symbol;
  - red, green, and orange text in light mode is stronger;
  - the loading comet is brighter on dark pages.
- **The Search, Git, and GitHub Sync screens are now fully in Indonesian.**

### Fixed
- **The home navigation bar is no longer cut off** on 320 dp screens.

## v1.0.83 (30 October 2026)

### New
- **Long chats are summarized automatically.** Once the context passes 300 thousand tokens, older turns become a summary and the newest turns stay whole. The limit can be changed in Settings → Usage (100–500 thousand tokens, or following the model's limit).
- **A new loading animation throughout the app**: a spinning comet.
  - A large comet is used when a screen waits for data, a small one on buttons or rows.
  - Its colour follows the theme, and the animation stops when animations are turned off in the system.

### Improved
- **While summarizing, the chat shows "Summarizing context"** with a running time, then the number of tokens saved (for example 320k → 24k). Tap the row for an explanation.
- **A message sent while summarizing waits until it finishes**, no longer refused.
- **Restoring a backup, preparing a deploy, and starting a chat end with a tick (success) or cross (failure)** just before the dialog closes.
- **Background work is tidier**: its notes are bounded, there is a per-chat limit, and its result stays even if sending failed for a while.

### Fixed
- **The clock on a turn that stopped or failed states its status**, not a green "Done".
- **Temporary copies from paste and share are cleaned from the cache after a day**, and leftover restore files are cleaned when the app opens.

## v1.0.80 (30 October 2026)

### New
- **Background work.** The agent can run a long command (build, test, a big install) in the background and go on with other work.
  - When it finishes, the agent is called back into the same chat with the result, without a message from you.
  - The limit is 60 minutes, and the work can be stopped from its card.
- **AI work time shown right in the chat.** Blue shimmering text counts the time while the agent works, then turns green and stops at the finish time. The time is still kept when the chat is opened again.
- **Paste a picture into the composer**: long-press → Paste image, or use the + button. An image from the keyboard becomes an attachment right away.
- **A picture the agent read appears as a thumbnail on the tool card**; tap for full screen.
- **Server automatic backup**, every hour when something changed.
  - Encrypted, and containing everything: including API keys and `.git`, without dependencies.
  - The newest backup is brought to the phone, and offered for restore when you go back to the phone agent.
- **The server and box guides are now inside the app.**

### Improved
- **Git: tap a changed file to see its contents.** Pictures show as pictures, text shows in full, and a binary file is named with its type and size.
- **Every waiting action gives a sign and cannot be triggered twice**, for example sending a message, deploying, picking a model, and GitHub Sync.
- **"Stop & switch" shows "Stopping the agent…"** while it happens.

### Fixed
- **Diff, stage, unstage, and discard changes are now correct for projects in a repository subfolder.**
- **The Pull and Push buttons are no longer cut off.**

## v1.0.77 (29 October 2026)

### New
- **Links in chat bubbles can be tapped.** Before opening in the browser there is a confirmation, and a domain can be marked "Always trust" (managed in Settings → Trusted domains).

### Improved
- **The agent's thinking appears as a 3-line preview.** Tap to open up to 12 lines that can be scrolled to the end.
- **A message sent while the agent is still working appears right away** with a "Waiting for its turn" label, and can be cancelled.
- **Pasted text of 10 lines or more becomes an attachment automatically.**

## v1.0.75 (28 October 2026)

### Improved
- **Updating on the server also updates the box files**, not only the agent.
  - The agent is restarted after the running work finishes.
  - If copying the update is interrupted, the old version is still treated as installed, so Update is safe to try again.
- **A "Copy my edits" button when a file being edited is changed by the agent**, available before choosing Reload or Overwrite.
- **The folder picker shows a loading state** and a Try again button.
- **Indonesian terms are more consistent.**

### Fixed
- **Server mode: commands inside the box no longer hang** after the box is first created.
- **The box stays alive when the server agent is restarted or updated.**

## v1.0.73 (28 October 2026)

### New
- **The agent on your own server (VPS).** The agent can run 24 hours on your VPS, and keeps working when the app is closed or the phone is off. Open Settings → Agent on a VPS / server.
- **Setup without downloading anything**:
  1. copy one command from the app;
  2. paste it in the server terminal (Ubuntu/Debian);
  3. paste the setup code the server prints into the app.

  The server is tested right away before the agent is used.
- **Every feature works on the server**: chat, files, editor, HTML preview, dev server, terminal, backups, and attachments.
- **Phone chats and server chats are separate** and can be switched back and forth.
- **A dropped connection reconnects on its own**, then the chat catches up without duplicate messages.
- **The agent's commands run inside the box**, a separate container on the server.
- **Notifications through ntfy when the app is closed.** They contain only a general title, no chat contents.
- **A server health card, a checklist, and a "When something goes wrong" guide** right in the app.

## v1.0.65 (28 October 2026)

- A server-mode preparation release; its features are announced in v1.0.73.

## v1.0.63 (28 October 2026)

- A server-mode preparation release; its features are announced in v1.0.73.

## v1.0.54 (28 October 2026)

### New
- **The cost of every answer is visible** next to the copy button and the model name: tokens and estimated credits for one turn, with subagent costs separate. Tap for the request details, tokens including cache, credits, and rupiah.
- **Tasks: swipe a finished, failed, or cancelled task left or right to delete it**, with an Undo button.
- **An existing repo on the phone can be pulled and switched branches** right from the repository list.

### Improved
- **Long pasted text** (more than 1,000 characters or 15 lines) becomes a "Pasted content" attachment automatically, so the composer stays tidy.
- **The app is no longer heavy while the agent writes a long file.** While writing, only the newest lines show, with the line count and size.
- **The bottom notification buttons (Undo, Open, View) are readable in the dark theme.**

### Fixed
- **A message queued to a running subagent is really sent.** Before, the subagent stopped with a failed status instead.
- **A subagent is no longer marked failed when the connection dropped and was then retried successfully.**
- **GitHub login no longer stops working after a few hours** ("401 Bad credentials").
  - The session is extended automatically.
  - The Accounts screen shows a "Sign in again" button when the session is no longer valid, and no longer claims push is active.
- **Repos with the same name from different owners are no longer mixed up.**

## v1.0.51 (27 October 2026)

### New
- **The Usage screen shows the GripHub account's real figures**:
  - balance, credits used today, and billing per model;
  - the latest requests with cost, tokens, and a "Minimum" or "Not charged" mark;
  - a low-credit warning, an estimate of days left, and the nearest credit expiry date.

### Improved
- **The daily budget uses today's real billing (WIB)**, so it stops on time.
- **Cost estimates are far more accurate**: cached tokens and the per-request minimum price are counted.
- **Automatic cache warming is turned off**, because it actually added cost.
- **The model picker shows complete information**: rates, per-request minimum, running promos, and models that are unavailable.
  - The model list updates automatically, and there is a "Refresh models" button.
- **Make image shows the model and price per image.**
- **The subagent card shows the model and thinking level used.** Its cost rises live at every completed step with details, and its cost limit stops on time.
- **Wide tables in answers can be scrolled left and right.**

### Fixed
- **The copy button and model name only appear after the answer has really finished.**

## v1.0.49 (27 October 2026)

### Improved
- **The subagent card appears exactly where the agent calls it in the chat.**
  - Its status is clear: running, asking for approval, queued, stopping, done, failed, or stopped, with a smooth animation.
  - Approvals can be answered right from the card (Reject, Always, Allow).
  - Its details show time, tokens, and estimated cost.
- **Subagent settings are updated**:
  - the time limit can be "No limit";
  - custom values accept fractional credits;
  - approval can be "Same as chat";
  - there is a new "Subagent running" notification.
- **Switching or creating a chat while the agent is working asks first**, no longer stopping the work silently.
- **The editor warns when a file is changed by the agent** before you save.
- **"Discard changes" shows the files that will be deleted**, and you can choose which are kept.

### Security
- **Deploying over SSH no longer uploads secret files** such as `.env` and other dotfiles. Before it starts, a confirmation shows the server, folder, and files not uploaded.

### Fixed
- **Reinstalling or replacing the Linux container no longer deletes the old container** when the download fails.

## v1.0.47 (27 October 2026)

### Fixed
- **Subagents can now be used.** Before, the agent answered that the tool was not available; now the command really runs a subagent inside the chat.

### Improved
- **The subagent settings screen is tidier**: selected choices are clearer, text is easier to read, the word "credit" is consistent, and the layout is tighter (including compact mode).

## v1.0.42 (27 October 2026)

### New
- **Subagents are introduced**: the agent can split work into subagents that run on their own, with cards, settings, and notifications. Fully working only from v1.0.47.

## v1.0.40 (26 October 2026)

### Improved
- **Release notes are now written for users** and start from this release, no longer generated automatically.

## v1.0.39 (26 October 2026)

### Improved
- Chat and agent interface updates, and sent attachments now show correctly in the chat.

## v1.0.13 (26 October 2026)

### Improved
- **The agent is limited per request**, so research does not spin forever.
- **The APK is now published from the public releases page**, so the in-app updater takes it from there.

---

# Early builds

GripHub's first builds before the public release. Their numbering is separate from the list above, so versions like v1.0.13 and v1.0.35 here have different contents from the same-numbered versions above.

## v1.0.35 (26 October 2026)

### Improved
- **Motion in chat**: agent status, tool rows, and approval cards are now animated with the same durations and curves (fast 150 ms, normal 240 ms).

## v1.0.33 (26 October 2026)

### Improved
- **The chat is polished throughout**: text is translated, the composer is tidied, and the Stop button stays usable while the agent works.
- **The tools screen is tidied and translated.**
- **Text contrast over accent colours is fixed.**
- **The Chat/Project tabs, the model picker, and project terms are made consistent.**

## v1.0.31 (26 October 2026)

### New
- **Repo card**: the repo and branch show on the context card, with a button for the active repo.
- **CI status shown in the repo header.**
- **A button to run the last terminal command again.**

### Improved
- **The last repo stays active, and the active repo chip shows on every screen**, with the same repo drawer and context header on every screen.
- **Success and error messages show right in the terminal and chat.**
- **The repo details panel is tidied.**

## v1.0.29 (25 October 2026)

### New
- **Favourite models**: a "Favourites" section above the model picker and a star on every model row. The choice is saved on the phone.

## v1.0.28 (25 October 2026)

### Improved
- **Back gesture: a page swiped back moves fully off the screen**, no longer stopping halfway and then disappearing.

## v1.0.26 (25 October 2026)

### New
- **The TinyFish search engine** as a web search provider for the agent.

### Improved
- **Terminal history can be tapped to edit it first** before running, and its view shows the full text.
- **The terminal prompt is protected** so it is not sent by accident.
- **The licences screen is removed from Settings.**

## v1.0.24 (25 October 2026)

### New
- **The welcome screen slides** when GripHub is first opened.

## v1.0.18 (25 October 2026)

### Improved
- **A large fix pack from a full audit** of the first builds (stages 1–5).
- **Remaining traces of the old app identity are cleaned up**, and the APK file name now starts with `griphub-`.

## v1.0.13 (25 October 2026)

### New
- **The first GripHub build.** Usage cost estimates are calculated from GripHub's prices.
