using O = TypeflyGuide.WindowObservationPolicy;

int passed = 0;
void Check(bool pass, string name)
{
    if (!pass) throw new InvalidOperationException(name);
    passed++;
}

var window = new O.Window((IntPtr)10, 23, 42, 1, 2, 9, "Synthetic draft");
var scope = new O.LiveScope(window, window.Handle, GuideActive: true, ShowMe: true,
    OrdinaryTopLevel: true, Visible: true, Minimized: false, Cloaked: false, Locked: false,
    SessionConnected: true, InputDesktop: true, StopVisible: true, PermissionIntact: true, OsBorderRequired: true);
var binding = new O.Binding(O.Source.VerifiedProgrammaticWindow, window,
    OsBorderRequired: true, SecondaryWindowsExcluded: true, CursorExcluded: true);
var surface = new O.Frame(210, 1, 640, 400, Usable: true);
O Supported() => new(O.Support.ValidatedWindowOnlyBackend);
O.Ticket Pending(O p, long at = 100) => p.Request(scope, explicitLocalStart: true, at)
    ?? throw new InvalidOperationException("fixture could not request");
O.Ticket Ready(O p, long at = 100)
{
    var t = Pending(p, at);
    if (!p.Confirm(t, true, O.Access.AllowedProgrammatic, scope, at + 50)
        || !p.AdmitSource(t, binding, scope, at + 100))
        throw new InvalidOperationException("fixture could not start");
    return t;
}

var p = new O();
Check(p.Request(scope, true, 100) == null && p.State == (O.Phase.Off, O.End.Unsupported), "shipped default is disabled");
p = Supported();
Check(p.Request(scope, false, 100) == null && p.State.Phase == O.Phase.Off, "no explicit local start");
foreach (var s in new[] { scope with { Visible = false }, scope with { Locked = true },
         scope with { Foreground = (IntPtr)11 }, scope with { OrdinaryTopLevel = false },
         scope with { ShowMe = false }, scope with { InputDesktop = false },
         scope with { Window = window with { Lifetime = 0 } }, scope with { Window = window with { Document = "" } } })
{
    Check(Supported().Request(s, true, 100) == null, "initial no-scope or unavailable target");
}

var t = Pending(p);
var ownedDialog = scope with { Foreground = (IntPtr)12, OwnConsentPrompt = (IntPtr)12 };
Check(p.Heartbeat(t, ownedDialog, 110) && p.State.Phase == O.Phase.AwaitingConsent,
    "the app's known confirmation window may hold focus while nothing is captured");
Check(!p.OfferFrame(t, surface, ownedDialog, 130) && p.TryRead(t, ownedDialog, 130) == null, "no frames before confirmation");
Check(!p.Confirm(t, true, O.Access.AllowedProgrammatic, ownedDialog, 140) &&
      p.State == (O.Phase.Off, O.End.ScopeChanged), "return to the actual window before binding");
foreach (var (user, access, expected) in new[] { (false, O.Access.AllowedProgrammatic, O.End.Denied),
         (true, O.Access.Denied, O.End.Denied), (true, O.Access.Unknown, O.End.UnverifiedBinding) })
{
    p = Supported(); t = Pending(p);
    Check(!p.Confirm(t, user, access, scope, 150) && p.State == (O.Phase.Off, expected),
        "no capture without both explicit and programmatic consent");
}
p = Supported(); t = Pending(p);
Check(!p.AdmitSource(t, binding, scope, 145), "source cannot skip consent");
Check(!p.Confirm(t with { Generation = 999 }, true, O.Access.AllowedProgrammatic, scope, 150)
      && p.State.Phase == O.Phase.AwaitingConsent, "stale consent ticket ignored");
Check(!p.Heartbeat(t, scope, 100 + O.ConsentWaitMs) && p.State.End == O.End.Expired, "unanswered consent expires");

foreach (var b in new[] {
    binding with { Source = O.Source.PickerItem }, binding with { Source = O.Source.Display },
    binding with { Source = O.Source.Unknown }, binding with { Window = window with { Lifetime = 10 } },
    binding with { Window = window with { Process = 24 } }, binding with { SecondaryWindowsExcluded = false },
    binding with { CursorExcluded = false }, binding with { OsBorderRequired = false } })
{
    p = Supported(); t = Pending(p);
    Check(p.Confirm(t, true, O.Access.AllowedProgrammatic, scope, 150), "only matching user grant");
    Check(!p.AdmitSource(t, b, scope, 200) && p.State.Phase == O.Phase.Off && p.TryRead(t, scope, 210) == null,
        "no display/picker, wrong native source, or indicator/cursor/popup downgrade");
}
p = Supported(); t = Pending(p);
Check(p.Confirm(t, true, O.Access.AllowedProgrammatic, scope, 150), "valid consent");
Check(!p.AdmitSource(t, binding, scope with { StopVisible = false }, 200) && p.State.End == O.End.IndicatorLost,
    "stop button must be visible");
p = Supported(); t = Pending(p);
Check(p.Confirm(t, true, O.Access.AllowedProgrammatic, scope, 150), "valid consent before source timeout");
Check(!p.AdmitSource(t, binding, scope, 150 + O.StartWaitMs) && p.State.End == O.End.Expired, "native binding timeout");

p = Supported(); t = Ready(p);
Check(p.TryRead(t, scope, 201) == null, "active but no real frame yet");
Check(!p.OfferFrame(t, surface with { PresentedAtMs = 100 }, scope, 202), "capture from before actual binding rejected");
Check(!p.OfferFrame(t, surface with { PresentedAtMs = 220 }, scope, 203), "future timestamp rejected");
Check(p.OfferFrame(t, surface, scope, 210), "accept one healthy bounded frame");
var read = p.TryRead(t, scope, 210) ?? throw new InvalidOperationException();
Check(!p.OfferFrame(t, surface with { PresentedAtMs = 400 }, scope, 400), "copy throttle under 250 ms");
Check(p.OfferFrame(t, surface with { PresentedAtMs = 460 }, scope, 460) &&
      p.CanPresent(t, read, scope, 460), "a newer copy of identical pixels is not a content change");
Check(p.OfferFrame(t, surface with { PresentedAtMs = 710, ContentRevision = 2 }, scope, 710) &&
      !p.CanPresent(t, read, scope, 710), "old pending OCR cannot appear after the frame changes");
Check(!p.OfferFrame(t, surface with { PresentedAtMs = 950, ContentRevision = 1 }, scope, 950), "old native revision rejected");
Check(p.TryRead(t, scope, 1711) == null, "stale frame cannot be used even before session closes");
Check(!p.Heartbeat(t, scope, 2710) && p.State.End == O.End.NoFreshFrame, "frame liveness timeout ends the session");

foreach (var s in new[] {
    scope with { Foreground = (IntPtr)11, OwnConsentPrompt = (IntPtr)11 }, scope with { Locked = true },
    scope with { SessionConnected = false }, scope with { Visible = false }, scope with { Minimized = true },
    scope with { Cloaked = true }, scope with { InputDesktop = false }, scope with { GuideActive = false },
    scope with { Paused = true }, scope with { ShowMe = false }, scope with { StopVisible = false },
    scope with { OsBorderRequired = false }, scope with { PermissionIntact = false },
    scope with { Window = window with { InteractiveSession = 3 } }, scope with { Window = window with { ProcessStart = 3 } },
    scope with { Window = window with { Thread = 99 } }, scope with { Window = window with { Document = "Same HWND, other file" } },
    scope with { Window = window with { Lifetime = 11 } } })
{
    p = Supported(); t = Ready(p);
    Check(p.OfferFrame(t, surface, scope, 210), "fixture first frame");
    read = p.TryRead(t, scope, 210) ?? throw new InvalidOperationException();
    Check(!p.CanPresent(t, read, s, 211) && p.State.Phase == O.Phase.Off && p.TryRead(t, scope, 212) == null,
        "live veto immediately revokes frame: visibility, scope, session, lock, consent, indicator, or mode");
}

foreach (var bad in new[] { surface with { ExcludedOrProtected = true }, surface with { Usable = false },
                            surface with { Width = 1920 }, surface with { Height = 0 } })
{
    p = Supported(); t = Ready(p);
    Check(!p.OfferFrame(t, bad, scope, 210) && p.State.End == O.End.RejectedSurface,
        "protected, unavailable, or oversize surface is never retained/substituted");
}

p = Supported(); t = Ready(p);
Check(p.OfferFrame(t, surface, scope, 210), "fresh before Stop");
read = p.TryRead(t, scope, 210) ?? throw new InvalidOperationException();
p.Stop();
Check(p.State == (O.Phase.Off, O.End.Stopped) && p.TryRead(t, scope, 211) == null &&
      !p.OfferFrame(t, surface, scope, 212), "Stop revokes immediately, callbacks cannot resurrect it");
var next = Ready(p, 2_000);
Check(next.Generation != t.Generation, "fresh consent and binding means new generation");
p.SourceClosed(t);
Check(p.OfferFrame(next, surface with { PresentedAtMs = 2110 }, scope, 2110) &&
      !p.CanPresent(next, read, scope, 2111), "old close/old read cannot affect new generation");
p.SourceClosed(next);
Check(p.State == (O.Phase.Off, O.End.SourceClosed), "native source close stops even if the window appears present");

p = Supported(); t = Ready(p);
Check(!p.Heartbeat(t, scope, 199) && p.State.End == O.End.ClockChanged, "invalid monotonic order stops");
p = Supported(); t = Ready(p);
for (long now = 210; now < 150 + O.SessionLimitMs; now += O.AcceptIntervalMs)
    if (!p.OfferFrame(t, surface with { PresentedAtMs = now }, scope, now))
        throw new InvalidOperationException("lifetime fixture stopped early");
Check(!p.Heartbeat(t, scope, 150 + O.SessionLimitMs) && p.State.End == O.End.Expired,
    "frames cannot extend 120-second consent");

Console.WriteLine($"PASS: {passed} Windows window-observation policy checks (synthetic metadata, no capture).");
