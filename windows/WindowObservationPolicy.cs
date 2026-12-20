namespace TypeflyGuide;

/// Dormant admission/lifetime rules for a future native, local-only observer.
/// No code in this type requests permissions, creates a capture session, acquires
/// pixels, registers OS hooks, transmits anything, or grants an input action.
internal sealed class WindowObservationPolicy
{
    internal enum Phase { Off, AwaitingConsent, AwaitingBinding, Live }
    internal enum Support { Unavailable, ValidatedWindowOnlyBackend }
    internal enum Access { Unknown, Denied, AllowedProgrammatic }
    internal enum Source { Unknown, PickerItem, Display, VerifiedProgrammaticWindow }
    internal enum End { None, Stopped, Unsupported, ScopeChanged, Denied, UnverifiedBinding, IndicatorLost,
                        Expired, NoFreshFrame, RejectedSurface, ClockChanged, SourceClosed }

    // Lifetime belongs to the native binding's watched HWND instance, not a
    // conversion of the reusable raw HWND or a title/size comparison.
    internal readonly record struct Window(IntPtr Handle, uint Process, uint Thread, long ProcessStart,
                                           uint InteractiveSession, ulong Lifetime, string Document)
    {
        internal bool Known => Handle != IntPtr.Zero && Process != 0 && Thread != 0 && ProcessStart > 0 &&
            InteractiveSession != 0 && Lifetime != 0 && !string.IsNullOrWhiteSpace(Document);
    }

    internal readonly record struct LiveScope(Window Window, IntPtr Foreground, bool GuideActive,
                                              bool ShowMe, bool OrdinaryTopLevel, bool Visible, bool Minimized,
                                              bool Cloaked, bool Locked, bool SessionConnected, bool InputDesktop,
                                              bool StopVisible, bool PermissionIntact, bool OsBorderRequired,
                                              bool Paused = false, IntPtr OwnConsentPrompt = default);

    internal readonly record struct Ticket(long Generation, Window Window);

    // These claims must come from a tested local/platform adapter. Nothing here
    // accepts assistant output, picker display names/sizes, or persisted permission.
    internal readonly record struct Binding(Source Source, Window Window, bool OsBorderRequired,
                                            bool SecondaryWindowsExcluded, bool CursorExcluded);
    internal readonly record struct Frame(long PresentedAtMs, long ContentRevision, int Width, int Height,
                                          bool Usable, bool ExcludedOrProtected = false);
    internal readonly record struct ReadStamp(long Generation, long Revision);

    internal const long ConsentWaitMs = 15_000, StartWaitMs = 2_000, SessionLimitMs = 120_000,
                        FreshMs = 1_000, AcceptIntervalMs = 250;
    internal const int MaxDimension = 1280;

    private readonly object gate = new();
    private readonly Support support;
    private Phase phase;
    private End ended;
    private Ticket? ticket;
    private long generation, requestedAt, authorizedAt, startedAt, checkedAt, revision;
    private Frame? latest;

    // The shipped application does not instantiate a supported backend.
    // The validated value is exercised only by the offline policy fixture.
    internal WindowObservationPolicy(Support support = Support.Unavailable) => this.support = support;
    internal (Phase Phase, End End) State { get { lock (gate) return (phase, ended); } }

    internal Ticket? Request(LiveScope scope, bool explicitLocalStart, long now)
    {
        lock (gate)
        {
            if (phase != Phase.Off || !explicitLocalStart) return null;
            if (support != Support.ValidatedWindowOnlyBackend) { ended = End.Unsupported; return null; }
            if (now < 0 || !Safe(scope, awaiting: false) || !scope.Window.Known) { ended = End.ScopeChanged; return null; }
            requestedAt = checkedAt = now;
            ticket = new Ticket(++generation, scope.Window);
            phase = Phase.AwaitingConsent;
            ended = End.None;
            return ticket;
        }
    }

    internal bool Confirm(Ticket request, bool userConfirmedThisWindow, Access osAccess, LiveScope current, long now)
    {
        lock (gate)
        {
            if (phase != Phase.AwaitingConsent || ticket != request ||
                !Check(current, now, ownConsentPromptAllowed: false)) return false;
            if (!userConfirmedThisWindow || osAccess == Access.Denied)
                return Revoke(End.Denied);
            if (osAccess != Access.AllowedProgrammatic || !current.PermissionIntact)
                return Revoke(End.UnverifiedBinding);
            authorizedAt = now;
            phase = Phase.AwaitingBinding;
            return true;
        }
    }

    internal bool AdmitSource(Ticket request, Binding source, LiveScope current, long now)
    {
        lock (gate)
        {
            if (phase != Phase.AwaitingBinding || ticket != request ||
                !Check(current, now, ownConsentPromptAllowed: false)) return false;
            if (source.Source != Source.VerifiedProgrammaticWindow || source.Window != request.Window ||
                !source.SecondaryWindowsExcluded || !source.CursorExcluded)
                return Revoke(End.UnverifiedBinding);
            if (!source.OsBorderRequired || !current.OsBorderRequired || !current.StopVisible)
                return Revoke(End.IndicatorLost);
            startedAt = now;
            phase = Phase.Live;
            return true;
        }
    }

    internal bool Heartbeat(Ticket request, LiveScope current, long now)
    {
        lock (gate) return ticket == request && Check(current, now, ownConsentPromptAllowed: true);
    }

    internal bool OfferFrame(Ticket request, Frame frame, LiveScope current, long now)
    {
        lock (gate)
        {
            // Racing callbacks from a stopped/replaced session cannot affect the new one.
            if (phase != Phase.Live || ticket != request || !Check(current, now, ownConsentPromptAllowed: false)) return false;
            if (!frame.Usable || frame.ExcludedOrProtected || frame.Width is < 2 or > MaxDimension ||
                frame.Height is < 2 or > MaxDimension || frame.ContentRevision < 0)
                return Revoke(End.RejectedSurface);
            if (frame.PresentedAtMs < startedAt || frame.PresentedAtMs > now || now - frame.PresentedAtMs > FreshMs) return false;
            if (latest is { } prev && (frame.PresentedAtMs <= prev.PresentedAtMs ||
                frame.PresentedAtMs - prev.PresentedAtMs < AcceptIntervalMs || frame.ContentRevision < prev.ContentRevision))
                return false;
            // The future backend may preserve ContentRevision ONLY after verifying
            // the same bounded pixels. Arrival time never promotes old OCR to new content.
            if (latest is not { } seen || seen.ContentRevision != frame.ContentRevision ||
                seen.Width != frame.Width || seen.Height != frame.Height) revision++;
            latest = frame;
            return true;
        }
    }

    internal ReadStamp? TryRead(Ticket request, LiveScope current, long now)
    {
        lock (gate)
        {
            if (phase != Phase.Live || ticket != request || !Check(current, now, ownConsentPromptAllowed: false) ||
                latest is not { } frame || now - frame.PresentedAtMs > FreshMs) return null;
            return new ReadStamp(request.Generation, revision);
        }
    }

    internal bool CanPresent(Ticket request, ReadStamp original, LiveScope current, long now) =>
        TryRead(request, current, now) == original;

    internal void SourceClosed(Ticket request) { lock (gate) if (ticket == request) Revoke(End.SourceClosed); }
    internal void Stop() { lock (gate) if (phase != Phase.Off) Revoke(End.Stopped); }

    private static bool Safe(LiveScope s, bool awaiting) =>
        (s.Foreground == s.Window.Handle || (awaiting && s.Foreground != IntPtr.Zero && s.Foreground == s.OwnConsentPrompt)) &&
        s.GuideActive && s.ShowMe && !s.Paused && s.OrdinaryTopLevel && s.Visible && !s.Minimized && !s.Cloaked &&
        !s.Locked && s.SessionConnected && s.InputDesktop;

    private bool Check(LiveScope current, long now, bool ownConsentPromptAllowed)
    {
        if (now < checkedAt) return Revoke(End.ClockChanged);
        checkedAt = now;
        if (ticket is not { } active || current.Window != active.Window ||
            !Safe(current, awaiting: phase == Phase.AwaitingConsent && ownConsentPromptAllowed))
            return Revoke(End.ScopeChanged);
        if (phase == Phase.AwaitingConsent)
            return now - requestedAt < ConsentWaitMs || Revoke(End.Expired);
        if (!current.PermissionIntact) return Revoke(End.Denied);
        if (now - authorizedAt >= SessionLimitMs) return Revoke(End.Expired);
        if (phase == Phase.AwaitingBinding)
            return now - authorizedAt < StartWaitMs || Revoke(End.Expired);
        if (!current.StopVisible || !current.OsBorderRequired) return Revoke(End.IndicatorLost);
        return now - (latest?.PresentedAtMs ?? startedAt) < StartWaitMs || Revoke(End.NoFreshFrame);
    }

    private bool Revoke(End why)
    {
        // Synchronous state removal before any future native teardown.
        latest = null;
        ticket = null;
        revision = 0;
        phase = Phase.Off;
        ended = why;
        return false;
    }
}
