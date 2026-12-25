//
//  ZenStopQuestionAlert.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  The alert of a window's stop question (``ZenWindowSession/stopQuestion``).
//

import Foundation
import SwiftUI
import ZenAppSession

/// Asks over the window what a stop stops while sub-agents work.
///
/// Both stop buttons are destructive, so neither is the default button and
/// Return stops nothing; Esc presses Cancel. The session alone takes the
/// question away, so the binding writes nothing.
struct ZenStopQuestionAlert: ViewModifier {
    let session: ZenWindowSession

    func body(content: Content) -> some View {
        content.alert(
            ZenStopQuestion.title,
            isPresented: Binding(
                get: { session.stopQuestion != nil },
                set: { _ in }
            ),
            presenting: session.stopQuestion
        ) { question in
            button(.coordinatorOnly, role: .destructive, answering: question)
            button(.includingSubAgents, role: .destructive, answering: question)
            button(.continueTurn, role: .cancel, answering: question)
        } message: { question in
            Text(question.message)
        }
    }

    private func button(
        _ choice: ZenStopChoice,
        role: ButtonRole,
        answering question: ZenStopQuestion
    ) -> some View {
        Button(choice.title, role: role) {
            session.answerStop(question.id, with: choice)
        }
    }
}
