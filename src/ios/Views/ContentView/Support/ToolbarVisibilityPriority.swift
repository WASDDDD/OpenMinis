//
//  ToolbarVisibilityPriority.swift
//  Minis
//
//  [UI-261024-01] Toolbar item priorities, applied where the OS has them.
//

import SwiftUI

/// [UI-261024-01] Which toolbar items stay visible when the bar runs out of
/// room - iPhone Duo's narrow outer screen, where iOS moves the toolbar into a
/// vertical strip, a compact window, a long title. Items that do not fit go
/// to the system's own overflow menu (by their Label titles), lowest priority
/// first. iOS 27 and later; earlier systems keep their usual behaviour.
enum MinisToolbarPriority {
    case low, standard, high
    /// Above every other item: the last to leave the bar.
    case highest

    // [Purge build compat] ToolbarItemVisibilityPriority is an iOS 27 SDK API;
    // with the Xcode 26 toolchain no system priority is applied.
}

extension ToolbarContent {
    /// See `MinisToolbarPriority`.
    @ToolbarContentBuilder
    func minisVisibilityPriority(_: MinisToolbarPriority) -> some ToolbarContent {
        self
    }
}
