---
name: ios-simulator-preview
description: Use when the user asks to see or control this Mac's simulator from their iPhone, through T3 Connect or in T3's Device panel, or when another T3 thread has blocked the simulator for over an hour. Not for tests or ordinary app work, which the ios-simulator skill covers.
---

## Showing the simulator

Only open a preview when the user asks for one. The request stays valid while you finish that work or recover its connection.

Call `device_open`, using `device_list` first only if you don't know the ID. Once the preview opens, leave it open and confirm briefly. Don't launch an app, tap or take screenshots unless asked, or to diagnose a preview that failed. A preview works even while someone else holds the simulator.

To use an app in the preview, take the simulator as the `ios-simulator` skill describes.

## Asking another thread to release it

1. Note the session ID, host ID, device UUID and any workspace path from the `DEVICE_IN_USE` error. A `t3-…` session ID is not a thread ID, so don't pass it to `t3_thread_send`.
2. List candidate threads: match the workspace with `t3_project_list`, then `t3_thread_list` with `includeSubagents: true`, including settled threads. `t3_thread_search` skips subagents.
3. Find the owner. T3 derives the session ID from the thread, so compute it for each candidate, using the exact host ID and device UUID:

   ```python
   "t3-" + hashlib.sha256(json.dumps([thread_id, host_id, device_id], separators=(",", ":")).encode()).hexdigest()[:24]
   ```

   If none matches, check T3's `AgentDeviceTarget.ts` rather than guessing.
4. Read the thread with `t3_thread_read`, then send it one request with `t3_thread_send` (`mode: "auto"`), filling in the identifiers:

   > Please close your own device session SESSION for HOST / DEVICE using T3 device_close with shutdown:false, or your own bound agent-device close. Preserve app data and leave the simulator booted. Do not reopen it or resume unrelated project work. Report whether release succeeded and notify originating thread THREAD when done.

   A settled thread can still own the simulator, and sending wakes it. Never interrupt a running owner. Link the thread in your reply.
5. Once it confirms the release, carry on with the `ios-simulator` skill. If it's still blocked, report the owner and stop.

## Last resort

`simulator-cleanup --confirmed` stops **all** T3 device sessions on this Mac, so every other thread loses control; app data stays. Run it only when the user has explicitly approved that. Then reopen through the device tools and check that it responds.
