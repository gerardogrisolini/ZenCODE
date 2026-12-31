//
//  ZenProjectsPlaceholderView.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The detail of a window with no session: choose or add a project.
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTheme

/// The detail of a window with no session and none opening: the projects are
/// in the sidebar, and another one can be added from here
/// (``ZenFolderPanel/addProject(to:)``).
struct ZenProjectsPlaceholderView: View {
    let window: ZenWorkspaceWindow

    @Environment(\.zenPalette) private var palette

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder")
                .font(.system(size: 40))
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
            Text("Choose a project in the sidebar, or add one.")
                .font(ZenFonts.text)
                .foregroundStyle(palette.textMuted)
                .multilineTextAlignment(.center)
            Button {
                ZenFolderPanel.addProject(to: window)
            } label: {
                Text("Add Project…")
                    .font(ZenFonts.button)
            }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)
            .padding(.top, 6)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
