enum PointerRules {
    static func delivery(independent: Bool) -> String {
        let route = independent
            ? "Dedicated Tinkercad window. Typefly virtual pointer is available for CAD drags. When covered, the image comes from the design page itself. Prefer a visible palette or handle drag. Other actions may need foreground access."
            : "Regular Chrome window. Only the system mouse is available for confirmed CAD drags."
        return route + " Choose the action and endpoints only. The local app selects delivery using the user setting and handles any confirmation. Do not issue commands to simulate input."
    }

    static let actions = """
    - Typefly local tools (choose kind, no mouse scripts): open = click to reveal, change = apply a choice, type = edit field with text, key = shortcut, scroll = wheel on a pane, drag = one press/move/release. The Mac performs the gesture locally. Use only the listed fields and the current window's drag rules. Never output a series of intermediate pointer positions.
    - Match each visible target to a real action. Put the gesture and target in say. For movement, resizing and transfers set expect to an observable result, done=false and stop for a fresh view. Ticking boxes and filling fields need no fresh view in between: the Mac reads each control back itself. If missing, re-locate or hand off. Never count narration as execution.
    - Select one object with a single click (open to reveal handles, change for a radio choice). Verify highlight or checked state. To open a selected item use its Open control. Select all only on explicit request with verified focus (key Cmd+A), never on a Keynote canvas. For right-click use a visible context menu button or request manual help. Never invent action kinds. Use scroll on the intended pane, then locate the target again.
    - Move by drag only under the drag rules. Press at source, hold through movement and release at destination in one drag. Two clicks cannot replace it. Resize via a size handle where supported or type into the editable dimension field. Check axis, units, aspect lock and resulting value. Zoom only changes the view.
    - Only upload the user's specified file to the intended destination via Attach and the file picker. For download use the requested item's Download control. Verify filename and completion before claiming success. Leave final Upload, Submit or Send to the user as sensitive. Keep all confirmation steps.
    """
}
