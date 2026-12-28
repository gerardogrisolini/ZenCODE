//
//  ZenDiffMarker.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 28/12/26.
//
//  The change marker of a diff line.
//

import Foundation
import SwiftUI

/// The change marker of a diff line (`+`, `-`, `−`, or a space), in a column as
/// wide as the widest one: in the system font each marker has a width of its
/// own, and the sources after them would not start at one point.
public struct ZenDiffMarker: View {
    private let marker: String

    public init(_ marker: String) {
        self.marker = marker
    }

    public var body: some View {
        ZStack(alignment: .leading) {
            Text("+").hidden()
            Text(marker)
        }
    }
}
