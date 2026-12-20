# Windows local single-window observation: policy candidate only

**Disabled and not wired into the application.** This change does not capture or display
pixels, request OS permissions, add a menu item, save data, listen to the microphone, or
change the existing model/preview/MCP paths. Its test backend supplies synthetic frame
metadata only. The Windows app remains an unpackaged, self-contained WinForms EXE
targeting Windows SDK 19041.

## What would make a native path admissible

- The documented [GraphicsCapturePicker](https://learn.microsoft.com/en-us/uwp/api/windows.graphics.capture.graphicscapturepicker)
  lets the user choose a display **or** window. Its returned
  [GraphicsCaptureItem](https://learn.microsoft.com/en-us/uwp/api/windows.graphics.capture.graphicscaptureitem)
  exposes a display name and size, not a native handle or a window-vs-display property.
  Treat picker results as unverified for this policy; matching title/size is not identity.
  [Initializing the picker with an HWND](https://learn.microsoft.com/en-us/windows/apps/develop/ui/display-ui-objects)
  owns the picker dialog; it does not constrain or identify the capture target.
- [CreateForWindow](https://learn.microsoft.com/en-us/windows/win32/api/windows.graphics.capture.interop/nf-windows-graphics-capture-interop-igraphicscaptureiteminterop-createforwindow)
  is documented to bind an exact HWND but does not supply the picker consent. This candidate
  does **not** use it to go around a denied or unavailable consent flow. The proposed release
  route would first need a packaging/OS decision: Microsoft's
  [TryCreateFromWindowId](https://learn.microsoft.com/en-us/uwp/api/windows.graphics.capture.graphicscaptureitem.trycreatefromwindowid)
  requires a declared `graphicsCaptureProgrammatic` package-manifest capability and
  programmatic access on supported Windows builds. That capability and an accepted,
  interactive consent flow are not established for the currently shipped EXE.
- A future validated native adapter must require a fresh local confirmation naming
  one eligible ordinary window in Show Me, a successful OS permission check, and documented
  exact window binding. The adapter must recheck the window, foreground, original process,
  thread, session, and lifetime after asynchronous consent and before publishing data.
  [Windows documents HWND reuse](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-iswindow):
  use the real bound capture item's lifetime and its
  [Closed event](https://learn.microsoft.com/en-us/uwp/api/windows.graphics.capture.graphicscaptureitem.closed),
  not a recreated handle/title match. Never follow a replacement without a fresh local confirmation.
- Keep the [system capture border](https://learn.microsoft.com/en-us/uwp/api/windows.graphics.capture.graphicscapturesession.isborderrequired)
  and a visible in-app Stop control; do not ask for borderless capability. Keep the cursor
  and [secondary windows](https://learn.microsoft.com/en-us/uwp/api/windows.graphics.capture.graphicscapturesession.includesecondarywindows)
  excluded on a verified platform profile. Do not fall back to any desktop/monitor capture,
  window screenshot, unverified source, or workaround for protected/blank/denied content.
- At most one bounded latest frame may be retained by the future app, 1,280 pixels per side,
  accepted at most four times per second. This is an app retention cap, not a claim about
  compositor rate. A frame must be fresh, valid, and tied to the current source generation.
  Output may appear locally only while the read lease and content revision remain current.
  Revoke before asynchronous teardown on Stop, mode/scope/owner changes, close, minimize,
  hide/cloak, lost indicator or permission, foreground loss, stale source, session lock,
  disconnect/suspend/desktop change, or the two-minute deadline. Unlock never restarts it.
  Standard [session notifications](https://learn.microsoft.com/en-us/windows/win32/termserv/wm-wtssession-change)
  and independent current-scope checks are required before enabling. Do not switch desktops.

## Acceptance before enabling

1. Run `dotnet run --project tests/windows-window-observation/WindowObservationTests.csproj -c Release`.
   It tests consent/identity, indicator/lifetime, stale callbacks and frame/read invalidation
   without a graphics adapter, microphone, private data or real capture. A Windows Release
   compilation is another build check, not native acceptance.
2. On an isolated, supported interactive Windows client VM with default security and
   two synthetic ordinary windows, validate **both** app and OS consent and the capture border.
   Confirm only the named window's synthetic contents can be read, even with a same-title
   or same-process distractor or secondary popup. Verify screen/display selection cannot
   enter this path, no frame or OCR output survives Stop or target/session loss, and
   the blocked cases stay blocked after unlock, reopen, denied consent or app restart.
   Run with networking disabled; record assertions and counts, not frame images.
3. Verify real resize/DPI, hardware/driver availability, protected/blank/no-frame cases,
   and stop during read on the exact release packaging/profile. Do not change permissions,
   content protection or session settings to manufacture a pass. Noninteractive/headless
   hosted runs, missing prerequisites or unavailable consent are **blocked**, not passed.
