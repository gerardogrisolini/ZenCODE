//
//  TerminalStatusBar+Capacity.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation
import ZenCODERuntime

extension TerminalStatusBar {
    public func currentContextWindowStatus() -> DirectAgentContextWindowStatus? {
        if let latestContextWindow = state.latestContextWindow {
            return latestContextWindow
        }
        guard let latestModelID = state.latestModelID else {
            return nil
        }
        return DirectAgentContextWindowStatus(
            usedTokens: state.latestMetrics?.totalTokenCount,
            maxTokens: nil,
            modelID: latestModelID,
            isApproximate: true
        )
    }

    /// Rows the bottom layout reserves now; `0` while it is hidden
    /// (``setFooterHidden(_:)``).
    public func reservedRowsForOverlay() -> Int {
        guard state.isStarted, state.row > 0, state.columns > 0 else {
            return 0
        }
        return reservedBottomRowsLocked(state: &state)
    }

    /// Returns the number of physical rows in the active scrolling region.
    ///
    /// A transcript block may be replaced in place only when it fits in this
    /// region. Once it has scrolled beyond the top margin, a cursor-up/erase
    /// rewrite cannot distinguish its remaining rows from the transcript and
    /// could continue into this overlay.
    ///
    /// The primary screen always keeps its last row out of the region, so a
    /// hidden bottom layout (``setFooterHidden(_:)``), which reserves no row,
    /// leaves one row fewer than the whole screen.
    func scrollableOutputRowCapacity() -> Int? {
        guard state.isStarted, state.row > 0, state.columns > 0 else {
            return nil
        }
        return max(0, state.row - max(1, reservedBottomRowsLocked(state: &state)))
    }
}
