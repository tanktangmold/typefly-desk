namespace TypeflyGuide;

/// Outcome from evidence, never inferred from the number of clicks or an unverified planner message.
internal enum ReportOutcome { Answer, Checking, Complete, Partial, Stopped }

internal sealed class TaskEndReport(bool initiatedByVoice)
{
    private bool offered;
    public bool InitiatedByVoice { get; } = initiatedByVoice;
    public ReportOutcome Outcome { get; private set; } = ReportOutcome.Checking;
    public bool Terminal => Outcome != ReportOutcome.Checking;

    public void Resolve(ReportOutcome outcome)
    {
        if (!Terminal && outcome != ReportOutcome.Checking) Outcome = outcome;
    }

    public static ReportOutcome Checked(int? score, string? missing) =>
        score is >= 90 && string.IsNullOrWhiteSpace(missing) ? ReportOutcome.Complete : ReportOutcome.Partial;

    // Even a muted/typed first rendering consumes the opportunity to speak. Later
    // score details, preference changes and repeated render calls never repeat it.
    public bool OfferSpeech(bool enabled)
    {
        if (!Terminal || offered) return false;
        offered = true;
        return enabled && InitiatedByVoice;
    }
}
