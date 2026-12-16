//
//  PathPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//

import Foundation

/// How the terminal and the macOS app write a file-system path in a row, a
/// card, or a title.
public enum PathPresentation {
    /// `path` with the home directory replaced by `~`: `~` for the home
    /// itself, `~` and the rest for a path below it, otherwise `path` as it
    /// is. A trailing slash of `homeDirectory` is ignored, and an empty or
    /// root home abbreviates nothing.
    public static func abbreviatedHome(
        _ path: String,
        homeDirectory: String = NSHomeDirectory()
    ) -> String {
        let home = homeDirectory.hasSuffix("/") && homeDirectory.count > 1
            ? String(homeDirectory.dropLast())
            : homeDirectory
        guard !home.isEmpty, home != "/" else { return path }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }
}
