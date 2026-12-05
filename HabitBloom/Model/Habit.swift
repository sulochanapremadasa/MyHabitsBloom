//
//  Habit.swift
//  HabitBloom
//
//  Created by Sulochana Premadasa on 2026-08-11.
//

import Foundation
import SwiftData

// CloudKit sync requires every attribute to have a default (or be optional), no unique
// constraints, and optional relationships with an inverse.
@Model
final class Habit{
    var id : UUID = UUID()
    var name: String = ""
    var icon: String = "star.fill" // SF Symbol name
    var colorHex: String = "#FF5733"
    var createdAt: Date = Date()
    var targetDaysPerWeek: Int = 7
    var reminderTime: Date?
    // Scheduled weekdays using Calendar numbering (1 = Sunday ... 7 = Saturday).
    // Default keeps existing habits scheduled every day after migration.
    var targetWeekdays: [Int] = [1, 2, 3, 4, 5, 6, 7]

    // Stored as optional for CloudKit; `originalName` keeps the existing on-disk relationship.
    @Relationship(deleteRule: .cascade, originalName: "logs", inverse: \HabitLog.habit)
    var storedLogs: [HabitLog]? = []

    /// Non-optional view of the logs so call sites don't have to unwrap.
    var logs: [HabitLog] {
        get { storedLogs ?? [] }
        set { storedLogs = newValue }
    }

    init( name: String, icon: String = "star.fill", colorHex: String = "#FF5733", targetWeekdays: [Int] = [1, 2, 3, 4, 5, 6, 7], reminderTime: Date? = nil) {
        self.id = UUID()
        self.name = name
        self.icon = icon
        self.colorHex = colorHex
        self.createdAt = Date()
        self.targetWeekdays = targetWeekdays
        self.targetDaysPerWeek = targetWeekdays.count
        self.reminderTime =  reminderTime
    }

    /// Whether the habit is scheduled on the weekday of the given date
    func isScheduled(on date: Date, calendar: Calendar = .current) -> Bool {
        targetWeekdays.contains(calendar.component(.weekday, from: date))
    }
}
