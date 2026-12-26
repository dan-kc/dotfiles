---
name: ios-simulator
description: Use before running anything on this Mac's iOS simulator, whether tests or opening, tapping and screenshotting an app, and whenever a device tool reports `DEVICE_IN_USE` or `SESSION_IDLE_EXPIRED`.
---

This Mac has one simulator, iPhone 18 Pro `@device@`, shared by every project, worktree and agent. `sim-claim` hands it out first come, first served. Never boot, create, clone or erase a simulator, and never point `xcodebuild` at one yourself: a second booted simulator costs memory other agents need.

The project skill has the build command, app path and bundle ID.

## Tests

Run the project's test command. It compiles first, then queues through `sim-claim --test` and releases when the tests finish. An owner called `sim-claim-<dir>-<pid>` is such a run: wait for it, never stop it.

For any other script that needs the simulator, use `sim-claim -- <command>`, which sets `SIM_CLAIM_UDID`.

## Using an app

1. Build first; compiling doesn't need the simulator.
2. Call `device_open` for your `agent-device` command. This doesn't take the simulator.
3. Run `sim-claim --open <agent-device command> <bundle-id> [open args]`, never a bare `open`, with a 600000 ms shell timeout. It exits 0 once you hold the simulator.
4. Install your own build with `<agent-device command> install <bundle-id> <path-to-.app>`: another worktree may have replaced it. App data is shared between worktrees, so don't assume state you left earlier.
5. Use the `agent-device` command for launches, taps, text and recordings, and `device_screenshot` to look.
6. Release with `device_close` and `shutdown:false` as soon as the step is done, even mid-task. Never hold it through builds or long reasoning.

## When it's busy

- **Exit 75:** still queued after 9 minutes. Re-run the identical command straight away; a gap over 3 minutes loses your place. Tell the user once that you're queued, and keep going for up to 60 minutes.
- **Still blocked after 60 minutes:** use the `ios-simulator-preview` skill to ask the owner to release it.
- **`SESSION_IDLE_EXPIRED`:** claims expire after 20 idle minutes. Call `device_open` again and repeat from step 3.

Never stop another session, delete lock or queue files, kill automation processes or erase app data to get in.
