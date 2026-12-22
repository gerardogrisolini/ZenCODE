//
//  SwiftFeatureRuntime+Reload.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/06/26.
//

import FeatureKit
import Foundation
import ToolCore

extension SwiftFeatureRuntime {
    /// Reloads the feature bundles, then revokes the exposure of each
    /// registered feature whose reloaded routing takes a namespace it does
    /// not own (``revokeExposuresOutsideTheirNamespace()``), whoever caused
    /// the reload.
    func reloadFeatureBundles() async {
        runtimeDiscoveredToolsByFeatureID.removeAll()
        persistentProcessReloadCount += 1
        acceptsPersistentProcessRequests = false
        screenShare.endAll()
        let processes = Array(persistentProcessesByFeatureID.values)
        persistentProcessesByFeatureID.removeAll()
        for process in processes {
            await process.shutdown()
        }
        features = explicitFeatures ?? Self.defaultFeatureBundles(
            searchRoots: featureSearchRoots,
            fileManager: fileManager
        )
        advanceCatalogRevision()
        revokeExposuresOutsideTheirNamespace()
        persistentProcessReloadCount -= 1
        if persistentProcessReloadCount == 0, !persistentProcessesWereShutDown {
            acceptsPersistentProcessRequests = true
        }
    }
}
