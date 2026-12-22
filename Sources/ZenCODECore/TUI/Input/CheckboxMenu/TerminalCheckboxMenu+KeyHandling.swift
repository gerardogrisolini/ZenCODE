//
//  TerminalCheckboxMenu+KeyHandling.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

extension TerminalCheckboxMenu {
    static func apply<Value: Hashable>(
        key: Key,
        items: [TerminalCheckboxMenuItem<Value>],
        state: inout SelectionState<Value>,
        focusedIndex: inout Int
    ) -> SelectionAction {
        switch key {
        case .up:
            focusedIndex = max(0, focusedIndex - 1)
            if case .single = state { state = .single(items[focusedIndex].value) }
        case .down:
            focusedIndex = min(items.count - 1, focusedIndex + 1)
            if case .single = state { state = .single(items[focusedIndex].value) }
        case .toggle:
            switch state {
            case var .multiple(selectedValues):
                let item = items[focusedIndex]
                guard item.isSelectable else { break }
                selectedValues.formSymmetricDifference([item.value])
                state = .multiple(selectedValues)
            case .single:
                state = .single(items[focusedIndex].value)
                return .submit
            }
        case .selectAll:
            if case .multiple = state {
                state = .multiple(Set(items.lazy.filter(\.isSelectable).map(\.value)))
            }
        case .selectNone:
            if case .multiple = state { state = .multiple([]) }
        case .submit:
            if case .single = state { state = .single(items[focusedIndex].value) }
            return .submit
        case .cancel:
            return .cancel
        case .tab:
            break
        case .resize:
            break
        case .unknown:
            break
        }
        return .continue
    }
}
