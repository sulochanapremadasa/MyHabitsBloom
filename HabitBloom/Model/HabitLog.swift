//
//  HabitLog.swift
//  HabitBloom
//
//  Created by Sulochana Premadasa on 2026-08-11.
//

import Foundation
import SwiftData

@Model
final class HabitLog {
    var id : UUID = UUID()
    var date : Date = Date()
    var isCompleted : Bool = true
    
    /// Inverse of `Habit.storedLogs`, required for CloudKit sync.
    var habit: Habit?
    
    init(date: Date = Date(), isCompleted: Bool = true) {
        self.id = UUID()
        self.date = Calendar.current.startOfDay(for: date)
        self.isCompleted = isCompleted
    }
}
