//
//  ZenLiveSidebarRow.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The row of Live in the sidebar, above the projects: what it does now, its
//  model, and its stop.
//

import Foundation
import SwiftUI
import ZenAppSession
import ZenAppTheme

/// Live in the sidebar: a click shows it, and starts it when it is off. It
/// says what the voice does and how many notices of the guided sessions wait,
/// and has the button that stops it. The state of the voice is read here, so
/// its changes do not run the sidebar's body.
struct ZenLiveSidebarRow: View {
    let window: ZenWorkspaceWindow
    let live: ZenLiveController
    let liveModels: ZenLiveModels

    @Environment(\.zenPalette) private var palette

    /// One width for the icon, so the model starts under the name.
    private static let iconWidth: CGFloat = 17
    private static let spacing: CGFloat = 8

    var body: some View {
        let isShown = window.isShowingLive
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Self.spacing) {
                Button(action: window.showLive) {
                    HStack(spacing: Self.spacing) {
                        Image(systemName: "waveform")
                            .foregroundStyle(isShown ? palette.accent : palette.textMuted)
                            .frame(width: Self.iconWidth)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Live")
                                .font(ZenFonts.text)
                                .foregroundStyle(palette.textPrimary)
                                .fontWeight(isShown ? .semibold : .regular)
                            Text(status)
                                .font(ZenFonts.small)
                                .foregroundStyle(shownFailure == nil ? palette.textMuted : palette.failureMessage)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(live.state == .stopping)
                // The row only says that the start failed.
                .accessibilityValue(shownFailure ?? "")
                .help(shownFailure ?? (live.isActive ? "Show Live" : "Start Live, the voice that drives the sessions"))
                if isShown {
                    Image(systemName: "checkmark")
                        .font(ZenFonts.glyph)
                        .foregroundStyle(palette.accent)
                        .accessibilityLabel("Current session")
                } else if let session = live.session {
                    // On screen, its conversation says it.
                    ZenSessionActivityMark(session: session)
                }
                if live.isActive {
                    stopButton
                }
            }
            let models = menuModels
            if models.count > 1 {
                ZenLiveModelMenu(live: live, models: models)
                    .padding(.leading, Self.iconWidth + Self.spacing)
            }
        }
    }

    /// The listed models, and the one in use when a new list left it out, so
    /// the menu always has it to check.
    private var menuModels: [ZenLiveModels.Model] {
        var models = liveModels.models
        if let current = live.currentModel, !models.contains(where: { $0.id == current.id }) {
            models.append(current)
        }
        return models
    }

    /// Why the last start failed, until the next one.
    private var shownFailure: String? {
        live.isActive ? nil : live.failure
    }

    private var status: String {
        let voice = switch live.voiceStatus {
        case .off where live.state == .stopping: "Stopping…"
        case .off: shownFailure == nil ? "Off" : "Could not start"
        case .starting: "Starting…"
        case .listening: "Listening"
        case .paused: "Paused"
        case .speaking: "Speaking"
        case .muted: "Voice off"
        }
        let notices = live.heldNoticeCount
        guard notices > 0 else { return voice }
        return "\(voice) · \(notices == 1 ? "1 notice" : "\(notices) notices")"
    }

    /// Stops Live at once, also while it starts or a turn runs, which `/exit`
    /// would wait for.
    private var stopButton: some View {
        Button {
            Task { await live.stop() }
        } label: {
            Image(systemName: "xmark")
                .font(ZenFonts.glyph)
                .frame(width: 12, height: 12)
        }
        .buttonStyle(.zenGlass(palette.textMuted))
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .accessibilityLabel("Stop Live")
        .disabled(live.state == .stopping)
        .help("Stop Live")
    }
}

/// The model of Live, and the menu that changes it, now while Live runs or for
/// its next start.
private struct ZenLiveModelMenu: View {
    let live: ZenLiveController
    let models: [ZenLiveModels.Model]

    @Environment(\.zenPalette) private var palette

    var body: some View {
        let title = live.currentModel?.title ?? "Model"
        Menu {
            Picker("Live model", selection: Binding(
                get: { live.currentModel?.id },
                set: { id in
                    if let id {
                        live.chooseModel(id)
                    }
                }
            )) {
                ForEach(models) { model in
                    Text(model.title).tag(Optional(model.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(title)
                .font(ZenFonts.small)
                .lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.zenGlass)
        .controlSize(.small)
        .disabled(!live.canChooseModel)
        .accessibilityLabel("Live model")
        .accessibilityValue(title)
        .help(help)
    }

    /// What the menu does, or why it is disabled.
    private var help: String {
        switch live.state {
        case .starting: "Wait for Live to start before changing the model"
        case .stopping: "Wait for Live to stop before changing the model"
        case .off, .running:
            live.canChooseModel
                ? "Choose the model of Live"
                : "Wait for the current line to finish before changing the model"
        }
    }
}
