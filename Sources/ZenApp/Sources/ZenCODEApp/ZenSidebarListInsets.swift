//
//  ZenSidebarListInsets.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 28/12/26.
//
//  The insets of the lists of the right sidebar.
//

import SwiftUI

/// The insets of the plain lists of the right sidebar (artifacts and memory),
/// which put the cards and the headers 12 pt from its edges, like the search
/// field under the list.
///
/// A plain `List` already sets its rows and headers 8 pt from the leading edge
/// and 9 pt from the trailing one on macOS, so the insets only add the rest.
enum ZenSidebarListInsets {
    /// For `listRowInsets`, with a 12 pt gap between two cards.
    static let row = EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 3)
    /// For `padding`: a section header ignores `listRowInsets`.
    static let header = EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 3)
}
