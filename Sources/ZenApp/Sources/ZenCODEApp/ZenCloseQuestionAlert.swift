//
//  ZenCloseQuestionAlert.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 30/12/26.
//
//  The alert of a window's close question (``ZenWindowSession/closeQuestion``).
//

import Foundation
import SwiftUI
import ZenAppSession

/// Asks over the window, at `/exit`, whether the sessions it opened close too.
///
/// Closing them is destructive, so Return does not do it; Esc presses Cancel,
/// which closes nothing. The session alone takes the question away, so the
/// binding writes nothing.
struct ZenCloseQuestionAlert: ViewModifier {
    let session: ZenWindowSession

    func body(content: Content) -> some View {
        content.alert(
            ZenCloseQuestion.title,
            isPresented: Binding(
                get: { session.closeQuestion != nil },
                set: { _ in }
            ),
            presenting: session.closeQuestion
        ) { question in
            ForEach(ZenCloseChoice.allCases, id: \.self) { choice in
                Button(question.title(of: choice), role: role(of: choice)) {
                    session.answerClose(question.id, with: choice)
                }
            }
        } message: { question in
            Text(question.message)
        }
    }

    private func role(of choice: ZenCloseChoice) -> ButtonRole? {
        switch choice {
        case .openedToo: .destructive
        case .sessionAlone: nil
        case .cancel: .cancel
        }
    }
}
