//
//  SharedModelContainer.swift
//  HabitBloom
//
//  Created by Sulochana Premadasa on 2026-08-17.
//

import SwiftUI
import SwiftData

enum SharedModelContainer {
    
    static let appGroupIdentifier = "group.com.sulo.HabitBloom"

    static let cloudKitContainerIdentifier = "iCloud.com.sulo.HabitBloom"

    /// - Parameter cloudSync: Pass `true` from the app only. The widget shares the same store
    ///   file but must not mirror to CloudKit; the app picks up its writes from persistent history.
    static func create(cloudSync: Bool = false) throws -> ModelContainer {
        let schema = Schema([Habit.self, HabitLog.self])
        
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        )?.appendingPathComponent("HabitTracker.sqlite") else {
            fatalError("Could not retrieve App Group Container URL")
        }

        let config = ModelConfiguration(
            schema: schema,
            url: containerURL,
            cloudKitDatabase: cloudSync ? .private(cloudKitContainerIdentifier) : .none
        )
        return try ModelContainer(for: schema, configurations: [config])
    }
}
