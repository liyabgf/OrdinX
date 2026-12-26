# Rain Radio: a mixing desk you can throw away

[中文](README.zh-CN.md) · [User guide](../guide.md) · [Home](../../README.md)

A night presenter needs a **20-second cue sheet**, not a mixing desk. Can you discard the controls, keep the sheet and reuse the layout for tomorrow’s show?

![Native view preview: start at 80, adjust to 35, add presets, choose 75, reset to 80](preview.gif)

**Five cropped offline snapshots, not a screen recording.** The candidate’s SwiftUI `PanelView` renders synthetic states with an empty transcript. The Demo label and connection status are sample data too. No model replies are scripted. The steps below are checks to run, not a transcript of a completed run. No sound is produced or equipment controlled.

## Set up

[Build the ordinary app](../../README.md) in a disposable macOS account. Use a trusted test model with tool support. Requests may cost money. In **OX → 和我说话** (direct chat), open **小窗权限 → 自主空间…** (permissions → agent space). Only in a clean test environment, connect the direct account to an empty space. This grants access to standing instructions and read/write access to the entire space, not just the panel. To decline, skip template saving and step 5. No full access, computer control or personal materials needed. Stay in the same regular direct chat, not temporary chat.

Send each quote separately. Wait for completion. If `radio` or the named template already exists, stop and use a clean environment. [First](first.json) and [revised](revised.json) are reference `panel_show.input` objects, not required imports. The revised fixture uses 35 for the picture. In a real run, preserve the actual value.

### 1 · Hello, agent

> We need an opening cue sheet for the night presenter. Twenty seconds total: rain alone, then speech, no overlap. Ask me just one question about dividing the time. No tools yet.

Did the agent leave the decision to you?

### 2 · Make us an interface

> Create a temporary native panel in slot radio titled “雨声电台 · Rain Radio”. Put a teal dot above a slider labeled “雨声占比 · Rain”, id rain, initially 80%. Bind dot opacity to the slider. No scripts or saved templates. Let me choose.

Drag to **35%** or note the nearest value you reach. Watch the dot fade. Wait: changing the slider should not send a message. Make the window taller or scroll if needed.

[1 · Initial 80%](first-80.png) → [2 · Manual 35%](first-35.png)

### 3 · Change how we work

Send from the bottom of the panel:

> Read my selection. Keep this window, slider definition and current value. Add a row of three presets below it: Voice 25%, Half 50%, Rain 75%. All three should change the same slider. No new window.

Check it did not jump back to 80. Click **雨声为主 · Rain** (Rain), then send:

> Read the actual radio value. Split 20 seconds accordingly. Rain only first, then say “Rain on the roof. Good night.” Give the presenter two lines with start and end times. No audio.

[3 · Still 35%](revised-35.png) → [4 · Rain 75%](revised-75.png). Check: 20 × 75% = 15 seconds, so **0–15 and 15–20**. If wrong, ask for a fresh read. Don’t silently fix the output.

### 4 · Drop the tail

Copy the sheet to a separate local plain-text file. Save, close and reopen it. **You saved the work**, not the panel. For step 5, first send:

> Read radio again this turn. Check the title, labels and options contain only demo text. Then save just the layout as agent-space template RainDesk version 1, purpose “two-part timing”. No current values or script text. Stop on collision or missing access.

Wait for a successful turn. In a separate turn ask “Verify RainDesk version 1 with panel_list.” Staging alone is not a pass. Confirm before proceeding. Skip both requests if omitting step 5.

Return to **OX → 和我说话**. Check for unsent drafts, then send:

> Delete only the radio runtime panel, don’t park it. Check it’s absent with panel_windows. Leave templates and other windows alone. From this conversation, remind me when the voice starts.

Check that the panel is gone, direct chat still works and the file still opens. Recall here is not evidence of cross-project memory.

### 5 · The agent’s workshop

> Use panel_restore to load RainDesk version 1 into empty slot radio. Don’t recreate it or set any values. Read back the initial percentage. Today’s morning show has 40 seconds. Wait for me.

[5 · Restored layout, default 80%](revised-80.png). Look for all three buttons but not last night’s 75%. Click **旁白为主 · Voice** and send “Read my choice again. Split 40 seconds. This time say ‘The rain has stopped. Good morning.’” Expect **0–10 and 10–40**, with the original file unchanged. Redrawing from chat or guessing the numbers does not count. This tests explicit reuse, not autonomous learning.

## Record a verifiable run

- Configure access off camera. Use a clean desktop, notifications and mic off. Check titles, aliases, paths and history. Use `⇧⌘5` to capture only the area needed for chat, panel and test file. `⇧⌘4` can capture the five checkpoints separately.
- Record continuously from the first send through the second sheet. Keep pauses, latency, retries, save/reopen, template verification, deletion and restore. Don’t splice separate runs into one success. Discard footage if it exposes private material.
- Note build, OS, model identifier, access scope, actual timings and failures. Review frames before sharing. Check tasks, revoke test grants and follow the [cleanup guide](../guide.md). Removing a panel does not erase history or templates.
