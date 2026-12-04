import SwiftUI

/// The tint of a compact date picker (#67, part A of #45). On the iPhone the picker draws its text in the tint while
/// its popover is open, and the popover's chevron and today's number as well, over the system's glass; the brand tint
/// in dark (`#9791f1`) is 3.87:1 on the capsule and 3.6:1 on the chevron. `DatePickerTint` is a lighter tint for the
/// picker only, so the brand accent stays as it is everywhere else (`docs/development/look.md`, the accent table).
///
/// This file is the only place that names the colour; every `DatePicker(` of `Dokumentum/` takes `.datePickerTint()`
/// (`scripts/check-project.py` fails `lint` otherwise). On the Mac the compact picker is a text field in the primary
/// colour, so the modifier changes nothing there.
struct DatePickerTint: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
            content.tint(Color(.datePickerTint))
        #else
            content
        #endif
    }
}

extension View {
    /// The lighter tint for a date picker's text and popover on the iPhone; nothing on the Mac.
    func datePickerTint() -> some View {
        modifier(DatePickerTint())
    }
}
