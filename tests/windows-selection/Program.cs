using System.Drawing;
using P = TypeflyGuide.SelectionPrecision;

int passed = 0;
void Check(bool pass, string name)
{
    if (!pass) throw new InvalidOperationException(name);
    passed++;
}

Check(P.RequestedItem("Select “Agenda.docx”") == "Agenda.docx", "exact English user request");
Check(P.RequestedItem("请选中预算.xlsx") == "预算.xlsx", "exact Chinese user request");
Check(P.RequestedItem("議事録.docx を選択") == "議事録.docx", "exact Japanese user request");
Check(P.RequestedItem("Open Agenda.docx") == null, "opening not overwritten by selection");
Check(P.RequestedItem("Select all") == null, "no broad selection");
Check(P.RequestedItem("Select a.txt; open b.txt") == null, "no compound command");
Check(P.IsRequestedItem("Agenda.docx", "AGENDA.DOCX"), "exact Windows filename, case differences accepted");
Check(!P.IsRequestedItem("Agenda.docx", "Agenda backup.docx"), "no partial/neighbor name matching");

var doc = new IntPtr(8);
var sibling = new IntPtr(9);
var box = new Rectangle(-202, 206, 89, 29);
var item = new P.Target(doc, 76, "list item", "Agenda.docx", box);
Check(P.WindowAllowed(doc, 76, doc, doc, 76), "same exact foreground window and PID");
Check(!P.WindowAllowed(doc, 76, sibling, doc, 76), "same-app other foreground window");
Check(!P.WindowAllowed(doc, 76, doc, sibling, 76), "occluded or wrong hit root");
Check(!P.WindowAllowed(doc, 76, doc, doc, 77), "changed window owner PID");
Check(!P.WindowAllowed(IntPtr.Zero, 76, IntPtr.Zero, IntPtr.Zero, 76), "invalid hwnd");
Check(P.Same(item, item, true), "stable exact native target");
Check(!P.Same(item, item, false), "same name, bounds, kind and PID do not prove UIA identity");
Check(!P.Same(item, item with { Kind = "menu item" }, true), "different target role");
Check(!P.Same(item, item with { Name = "Agenda (new).docx" }, true), "stale label");
Check(!P.Same(item, item with { Box = new Rectangle(-199, 206, 89, 29) }, true), "moved element cannot be re-targeted");
Check(!P.Same(item, item with { Window = sibling }, true), "different document window");
Check(!P.Verified(true, false, 0, false), "delivery alone not success");
Check(!P.Verified(true, true, 1, false), "selected neighbor not success");
Check(!P.Verified(true, true, 2, true), "multi-selection not exact single selection");
Check(!P.Verified(false, true, 1, true), "lost target not success");
Check(P.Verified(true, true, 1, true), "exact app state independently observed");

var ledger = new P.Attempts();
Check(ledger.Begin(item), "first authorized Select may be attempted");
Check(ledger.Begin(item with { Name = "A different observed item" }), "separate target");
Check(!ledger.Begin(item), "repeat blocked after interleaving");
Check(!ledger.Begin(item with { Box = new Rectangle(-198, 200, 89, 29) }), "coordinate jitter does not evade suppression");
Check(ledger.Begin(item with { Window = sibling }), "different scope keeps its own evidence");
ledger.Confirm(item);
Check(ledger.Begin(item), "positive readback permits a genuinely new later selection");
Console.WriteLine($"PASS: {passed} deterministic Windows selection cases (no UI, mouse, or model).");
