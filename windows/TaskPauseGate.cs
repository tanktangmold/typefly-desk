namespace TypeflyGuide;

/// UI-thread-only fence. A manual hold is released by the visible Continue
/// command or by explicitly switching to read-only pointing. A cancelled or
/// replaced step remains stale even after that release.
internal sealed class TaskPauseGate
{
    public long Version { get; private set; }
    public bool Held { get; private set; }

    public void Advance(bool hold)
    {
        Version++;
        Held = hold;
    }

    public bool Allows(long version) => !Held && Version == version;

    public bool Allows(CancellationToken observed, CancellationToken current) =>
        !Held && observed.CanBeCanceled && observed == current && !observed.IsCancellationRequested;
}
