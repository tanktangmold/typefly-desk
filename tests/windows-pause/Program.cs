using TypeflyGuide;

int passed = 0;
void Check(bool ok, string name)
{
    if (!ok) throw new InvalidOperationException(name);
    Console.WriteLine($"PASS: {name}");
    passed++;
}

var gate = new TaskPauseGate();
using var a = new CancellationTokenSource();
using var b = new CancellationTokenSource();
var observed = a.Token;
long voice = gate.Version;
Check(gate.Allows(observed, a.Token), "current task token accepted when not held");
Check(gate.Allows(voice), "current session stamp accepted when not held");
Check(!gate.Allows(default, default), "missing generation rejected");
Check(!gate.Allows(observed, b.Token), "from another generation rejected before pause");
var checkNative = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
var staleDispatch = WaitBeforeFallback();
async Task<bool> WaitBeforeFallback()
{
    await checkNative.Task;
    return gate.Allows(observed, b.Token);
}

gate.Advance(true);
a.Cancel();
Check(gate.Held && !gate.Allows(observed, observed), "manual hold invalidates existing task even if a caller kept the old generation");
Check(!gate.Allows(b.Token, b.Token), "even a fresh token cannot authorize work during a manual hold");
Check(!gate.Allows(gate.Version) && !gate.Allows(voice), "both old and newly queued session callbacks refused during hold");

gate.Advance(false);
Check(!gate.Held && gate.Allows(b.Token, b.Token), "new work can proceed after release");
Check(!gate.Allows(observed, observed), "a cancelled token cannot be revalidated");
Check(!gate.Allows(voice), "legacy callback cannot outlive pause and release");
checkNative.SetResult(true);
Check(!await staleDispatch, "late synthetic native completion cannot dispatch after a new generation");

long autoYield = gate.Version;
gate.Advance(true);
gate.Advance(false);
Check(!gate.Allows(autoYield) && gate.Allows(gate.Version), "manual hold supersedes an old yield continuation");
Console.WriteLine($"ALL PASSED ({passed})");
