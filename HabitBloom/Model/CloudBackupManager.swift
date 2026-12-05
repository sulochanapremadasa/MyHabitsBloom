//
//  CloudBackupManager.swift
//  HabitBloom
//
//  Created by Sulochana Premadasa on 2026-12-05.
//

import Foundation
import SwiftData
import CloudKit
import UIKit
import WidgetKit

// MARK: - Backup Payload

/// Codable snapshot of every habit and its logs, uploaded to iCloud as a single file.
struct HabitBackupPayload: Codable {
    var version: Int = 1
    var createdAt: Date
    var habits: [HabitSnapshot]
}

struct HabitSnapshot: Codable {
    var id: UUID
    var name: String
    var icon: String
    var colorHex: String
    var createdAt: Date
    var targetWeekdays: [Int]
    var reminderTime: Date?
    var logs: [HabitLogSnapshot]
}

struct HabitLogSnapshot: Codable {
    var id: UUID
    var date: Date
    var isCompleted: Bool
}

// MARK: - Cloud Backup Manager

/// Handles the manual "Back Up" / "Restore" snapshot in the user's private iCloud database.
/// Day-to-day syncing between devices is done by SwiftData's CloudKit mirroring; this snapshot
/// is a safety net that survives deletes and can be restored right after a reinstall.
@MainActor
@Observable
final class CloudBackupManager {
    
    static let shared = CloudBackupManager()
    
    enum AccountState: Equatable {
        case checking
        case available
        case noAccount
        case restricted
        case unavailable
    }
    
    struct BackupInfo: Equatable {
        let date: Date
        let deviceName: String
        let habitCount: Int
        let logCount: Int
    }
    
    enum BackupError: LocalizedError {
        case noBackupFound
        case invalidBackup
        case nothingToBackUp
        
        var errorDescription: String? {
            switch self {
            case .noBackupFound: "No iCloud backup was found for this Apple Account."
            case .invalidBackup: "The iCloud backup couldn't be read."
            case .nothingToBackUp: "You don't have any habits to back up yet. If you reinstalled the app, tap Restore to bring your habits back."
            }
        }
    }
    
    private(set) var accountState: AccountState = .checking
    private(set) var latestBackup: BackupInfo?
    private(set) var isBackingUp = false
    private(set) var isRestoring = false
    
    private let container = CKContainer(identifier: SharedModelContainer.cloudKitContainerIdentifier)
    private var database: CKDatabase { container.privateCloudDatabase }
    
    // A single, fixed record keeps one latest backup per Apple Account.
    private let recordID = CKRecord.ID(recordName: "latest-habit-backup")
    private let recordType = "HabitBackup"
    
    private enum Field {
        static let payload = "payload"
        static let backupDate = "backupDate"
        static let deviceName = "deviceName"
        static let habitCount = "habitCount"
        static let logCount = "logCount"
    }
    
    private init() {}
    
    // MARK: Status
    
    /// Refreshes the iCloud account state and the metadata of the latest backup.
    func refreshStatus() async {
        do {
            switch try await container.accountStatus() {
            case .available: accountState = .available
            case .noAccount: accountState = .noAccount
            case .restricted: accountState = .restricted
            default: accountState = .unavailable
            }
        } catch {
            accountState = .unavailable
        }
        
        guard accountState == .available else {
            latestBackup = nil
            return
        }
        
        // Only fetch the small metadata fields, not the backup file itself.
        do {
            let results = try await database.records(
                for: [recordID],
                desiredKeys: [Field.backupDate, Field.deviceName, Field.habitCount, Field.logCount]
            )
            if let record = try results[recordID]?.get() {
                latestBackup = backupInfo(from: record)
            }
        } catch let error as CKError where error.code == .unknownItem {
            latestBackup = nil
        } catch {
            // Keep the last known value on transient errors.
        }
    }
    
    // MARK: Back Up
    
    /// Uploads a snapshot of all habits, replacing the previous backup.
    func backUp(habits: [Habit]) async throws {
        guard !habits.isEmpty else { throw BackupError.nothingToBackUp }
        isBackingUp = true
        defer { isBackingUp = false }
        
        let payload = HabitBackupPayload(createdAt: Date(), habits: habits.map(Self.snapshot(of:)))
        let data = try JSONEncoder().encode(payload)
        
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("HabitBackup-\(UUID().uuidString).json")
        try data.write(to: fileURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        
        let logCount = payload.habits.reduce(0) { $0 + $1.logs.count }
        let record = CKRecord(recordType: recordType, recordID: recordID)
        record[Field.payload] = CKAsset(fileURL: fileURL)
        record[Field.backupDate] = payload.createdAt
        record[Field.deviceName] = UIDevice.current.model
        record[Field.habitCount] = payload.habits.count
        record[Field.logCount] = logCount
        
        // `.allKeys` overwrites the existing backup without needing its server change tag.
        let (saveResults, _) = try await database.modifyRecords(
            saving: [record],
            deleting: [],
            savePolicy: .allKeys
        )
        if let result = saveResults[recordID] {
            latestBackup = backupInfo(from: try result.get())
        }
    }
    
    // MARK: Restore
    
    /// Downloads the latest backup and merges it into the local store.
    /// Existing habits are kept; missing habits and completion days are added back.
    /// - Returns: The number of habits that were added.
    @discardableResult
    func restore(into context: ModelContext) async throws -> Int {
        isRestoring = true
        defer { isRestoring = false }
        
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch let error as CKError where error.code == .unknownItem {
            throw BackupError.noBackupFound
        }
        
        guard let fileURL = (record[Field.payload] as? CKAsset)?.fileURL else {
            throw BackupError.invalidBackup
        }
        let payload: HabitBackupPayload
        do {
            payload = try JSONDecoder().decode(HabitBackupPayload.self, from: Data(contentsOf: fileURL))
        } catch {
            throw BackupError.invalidBackup
        }
        latestBackup = backupInfo(from: record)
        
        let calendar = Calendar.current
        let existing = try context.fetch(FetchDescriptor<Habit>())
        var habitsByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var addedCount = 0
        
        for snapshot in payload.habits {
            let habit: Habit
            if let match = habitsByID[snapshot.id] {
                habit = match
            } else {
                habit = Habit(
                    name: snapshot.name,
                    icon: snapshot.icon,
                    colorHex: snapshot.colorHex,
                    targetWeekdays: snapshot.targetWeekdays,
                    reminderTime: snapshot.reminderTime
                )
                habit.id = snapshot.id
                habit.createdAt = snapshot.createdAt
                context.insert(habit)
                habitsByID[snapshot.id] = habit
                addedCount += 1
            }
            
            // Add only the days that aren't already logged locally.
            var loggedDays = Set(habit.logs.map { calendar.startOfDay(for: $0.date) })
            for logSnapshot in snapshot.logs {
                let day = calendar.startOfDay(for: logSnapshot.date)
                guard !loggedDays.contains(day) else { continue }
                let log = HabitLog(date: logSnapshot.date, isCompleted: logSnapshot.isCompleted)
                log.id = logSnapshot.id
                habit.logs.append(log)
                loggedDays.insert(day)
            }
        }
        
        try context.save()
        Self.removeDuplicates(in: context)
        
        NotificationManager.syncAllNotifications(habits: try context.fetch(FetchDescriptor<Habit>()))
        WidgetCenter.shared.reloadAllTimelines()
        return addedCount
    }
    
    // MARK: Duplicate Cleanup
    
    /// CloudKit mirroring can't enforce unique IDs, so a habit restored from the snapshot and
    /// the same habit imported by sync can both exist. Merges habits sharing an `id` and
    /// removes repeated logs for the same day.
    static func removeDuplicates(in context: ModelContext) {
        guard let habits = try? context.fetch(FetchDescriptor<Habit>()) else { return }
        let calendar = Calendar.current
        var didChange = false
        var survivors: [Habit] = []
        
        for group in Dictionary(grouping: habits, by: \.id).values {
            // Keep the copy with the most history and fold the others into it.
            let sorted = group.sorted { $0.logs.count > $1.logs.count }
            guard let keeper = sorted.first else { continue }
            survivors.append(keeper)
            
            for duplicate in sorted.dropFirst() {
                var keeperDays = Set(keeper.logs.map { calendar.startOfDay(for: $0.date) })
                for log in duplicate.logs where !keeperDays.contains(calendar.startOfDay(for: log.date)) {
                    let copy = HabitLog(date: log.date, isCompleted: log.isCompleted)
                    copy.id = log.id
                    keeper.logs.append(copy)
                    keeperDays.insert(calendar.startOfDay(for: log.date))
                }
                context.delete(duplicate)
                didChange = true
            }
        }
        
        for habit in survivors {
            var seenDays = Set<Date>()
            for log in habit.logs {
                if !seenDays.insert(calendar.startOfDay(for: log.date)).inserted {
                    context.delete(log)
                    didChange = true
                }
            }
        }
        
        if didChange {
            try? context.save()
        }
    }
    
    // MARK: Helpers
    
    /// User-facing message for a failed backup or restore.
    func message(for error: Error) -> String {
        if let backupError = error as? BackupError {
            return backupError.localizedDescription
        }
        if let ckError = error as? CKError {
            switch ckError.code {
            case .notAuthenticated:
                return "Sign in to iCloud in the Settings app to use iCloud backup."
            case .networkUnavailable, .networkFailure:
                return "You're offline. Check your internet connection and try again."
            case .quotaExceeded:
                return "Your iCloud storage is full. Free up space and try again."
            case .serviceUnavailable, .requestRateLimited, .zoneBusy:
                return "iCloud is busy right now. Please try again in a moment."
            default:
                break
            }
        }
        return error.localizedDescription
    }
    
    private func backupInfo(from record: CKRecord) -> BackupInfo? {
        guard let date = record[Field.backupDate] as? Date else { return nil }
        return BackupInfo(
            date: date,
            deviceName: record[Field.deviceName] as? String ?? "Unknown device",
            habitCount: record[Field.habitCount] as? Int ?? 0,
            logCount: record[Field.logCount] as? Int ?? 0
        )
    }
    
    private static func snapshot(of habit: Habit) -> HabitSnapshot {
        HabitSnapshot(
            id: habit.id,
            name: habit.name,
            icon: habit.icon,
            colorHex: habit.colorHex,
            createdAt: habit.createdAt,
            targetWeekdays: habit.targetWeekdays,
            reminderTime: habit.reminderTime,
            logs: habit.logs.map { HabitLogSnapshot(id: $0.id, date: $0.date, isCompleted: $0.isCompleted) }
        )
    }
}
