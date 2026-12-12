//
//  LocalToolsSerialGroup.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Testing

/// Container suite: `.serialized` on a parent serializes every nested suite against each other.
/// Suites that touch the process-global `OperationMutationUncertainty` must live here.
@Suite(.serialized)
enum LocalToolsSerialGroup {}
