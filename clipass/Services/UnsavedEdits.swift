import Foundation
import SwiftData

/// Copies edits that have not been saved onto a freshly opened store connection.
/// A broken connection cannot save them itself, and the new connection would otherwise open without them.
@MainActor
enum UnsavedEdits {
    private struct MissingEdit: Error {}
    /// Nil keeps the current connection. A failed replay does not switch over to a context that dropped the edit.
    static func reopen(source: ModelContext, opening: () -> ModelContext?) -> ModelContext? {
        guard let destination = opening() else { return nil }
        do {
            try carry(from: source, to: destination)
            if destination.hasChanges { try destination.save() }
            return destination
        } catch {
            return nil
        }
    }

    static func carry(from source: ModelContext, to destination: ModelContext) throws {
        let deletedIDs = Set(source.deletedModelsArray.map(\.persistentModelID))
        let inserted = source.insertedModelsArray.filter { !deletedIDs.contains($0.persistentModelID) }
        let insertedIDs = Set(inserted.map(\.persistentModelID))
        let changed = source.changedModelsArray.filter {
            !insertedIDs.contains($0.persistentModelID) && !deletedIDs.contains($0.persistentModelID)
        }
        for model in source.deletedModelsArray {
            try delete(model, in: destination)
        }
        for model in inserted {
            try insert(model, into: destination)
        }
        for model in changed {
            try update(model, in: destination)
        }
        try restoreTagAssignments(from: inserted + changed, in: destination)
    }

    private static func insert(_ model: any PersistentModel, into destination: ModelContext) throws {
        switch model {
        case let app as IgnoredApp:
            destination.insert(IgnoredApp(id: app.id, bundleId: app.bundleId, name: app.name, isEnabled: app.isEnabled, createdAt: app.createdAt))
        case let pattern as IgnoredPattern:
            destination.insert(IgnoredPattern(id: pattern.id, name: pattern.name, pattern: pattern.pattern, isEnabled: pattern.isEnabled, createdAt: pattern.createdAt))
        case let rule as TransformRule:
            destination.insert(TransformRule(id: rule.id, name: rule.name, pattern: rule.pattern, replacement: rule.replacement, sourceAppFilter: rule.sourceAppFilter, isEnabled: rule.isEnabled, order: rule.order, createdAt: rule.createdAt))
        case let hook as Hook:
            destination.insert(Hook(id: hook.id, name: hook.name, pattern: hook.pattern, command: hook.command, sourceAppFilter: hook.sourceAppFilter, isEnabled: hook.isEnabled, order: hook.order, createdAt: hook.createdAt))
        case let action as ContextAction:
            destination.insert(ContextAction(id: action.id, name: action.name, command: action.command, contentFilter: action.contentFilter, replacesClipboard: action.replacesClipboard, showNotification: action.showNotification, isEnabled: action.isEnabled, order: action.order, createdAt: action.createdAt))
        case let pattern as RedactionPattern:
            destination.insert(RedactionPattern(id: pattern.id, name: pattern.name, pattern: pattern.pattern, category: pattern.category, isEnabled: pattern.isEnabled, isBuiltIn: pattern.isBuiltIn, createdAt: pattern.createdAt))
        case let tag as Tag:
            destination.insert(Tag(id: tag.id, name: tag.name, colorHex: tag.colorHex, createdAt: tag.createdAt))
        case let item as ClipboardItem:
            destination.insert(ClipboardItem(id: item.id, content: item.content, sourceApp: item.sourceApp, timestamp: item.timestamp, isPinned: item.isPinned, imageData: item.imageData, thumbnailData: item.thumbnailData, imageHash: item.imageHash))
        default:
            break
        }
    }

    private static func update(_ model: any PersistentModel, in destination: ModelContext) throws {
        switch model {
        case let app as IgnoredApp:
            guard let existing = try first(IgnoredApp.self, in: destination, where: { $0.id == app.id }) else { throw MissingEdit() }
            existing.bundleId = app.bundleId
            existing.name = app.name
            existing.isEnabled = app.isEnabled
        case let pattern as IgnoredPattern:
            guard let existing = try first(IgnoredPattern.self, in: destination, where: { $0.id == pattern.id }) else { throw MissingEdit() }
            existing.name = pattern.name
            existing.pattern = pattern.pattern
            existing.isEnabled = pattern.isEnabled
        case let rule as TransformRule:
            guard let existing = try first(TransformRule.self, in: destination, where: { $0.id == rule.id }) else { throw MissingEdit() }
            existing.name = rule.name
            existing.pattern = rule.pattern
            existing.replacement = rule.replacement
            existing.sourceAppFilter = rule.sourceAppFilter
            existing.isEnabled = rule.isEnabled
            existing.order = rule.order
        case let hook as Hook:
            guard let existing = try first(Hook.self, in: destination, where: { $0.id == hook.id }) else { throw MissingEdit() }
            existing.name = hook.name
            existing.pattern = hook.pattern
            existing.command = hook.command
            existing.sourceAppFilter = hook.sourceAppFilter
            existing.isEnabled = hook.isEnabled
            existing.order = hook.order
        case let action as ContextAction:
            guard let existing = try first(ContextAction.self, in: destination, where: { $0.id == action.id }) else { throw MissingEdit() }
            existing.name = action.name
            existing.command = action.command
            existing.contentFilter = action.contentFilter
            existing.replacesClipboard = action.replacesClipboard
            existing.showNotification = action.showNotification
            existing.isEnabled = action.isEnabled
            existing.order = action.order
        case let pattern as RedactionPattern:
            guard let existing = try first(RedactionPattern.self, in: destination, where: { $0.id == pattern.id }) else { throw MissingEdit() }
            existing.name = pattern.name
            existing.pattern = pattern.pattern
            existing.category = pattern.category
            existing.isEnabled = pattern.isEnabled
            existing.isBuiltIn = pattern.isBuiltIn
        case let tag as Tag:
            guard let existing = try first(Tag.self, in: destination, where: { $0.id == tag.id }) else { throw MissingEdit() }
            existing.name = tag.name
            existing.colorHex = tag.colorHex
        case let item as ClipboardItem:
            guard let existing = try first(ClipboardItem.self, in: destination, where: { $0.id == item.id }) else { throw MissingEdit() }
            existing.content = item.content
            existing.sourceApp = item.sourceApp
            existing.timestamp = item.timestamp
            existing.isPinned = item.isPinned
            existing.imageData = item.imageData
            existing.thumbnailData = item.thumbnailData
            existing.imageHash = item.imageHash
        default:
            break
        }
    }

    private static func delete(_ model: any PersistentModel, in destination: ModelContext) throws {
        switch model {
        case let app as IgnoredApp:
            if let existing = try first(IgnoredApp.self, in: destination, where: { $0.id == app.id }) { destination.delete(existing) }
        case let pattern as IgnoredPattern:
            if let existing = try first(IgnoredPattern.self, in: destination, where: { $0.id == pattern.id }) { destination.delete(existing) }
        case let rule as TransformRule:
            if let existing = try first(TransformRule.self, in: destination, where: { $0.id == rule.id }) { destination.delete(existing) }
        case let hook as Hook:
            if let existing = try first(Hook.self, in: destination, where: { $0.id == hook.id }) { destination.delete(existing) }
        case let action as ContextAction:
            if let existing = try first(ContextAction.self, in: destination, where: { $0.id == action.id }) { destination.delete(existing) }
        case let pattern as RedactionPattern:
            if let existing = try first(RedactionPattern.self, in: destination, where: { $0.id == pattern.id }) { destination.delete(existing) }
        case let tag as Tag:
            if let existing = try first(Tag.self, in: destination, where: { $0.id == tag.id }) { destination.delete(existing) }
        case let item as ClipboardItem:
            if let existing = try first(ClipboardItem.self, in: destination, where: { $0.id == item.id }) { destination.delete(existing) }
        default:
            break
        }
    }

    private static func restoreTagAssignments(from models: [any PersistentModel], in destination: ModelContext) throws {
        var items: [ClipboardItem] = []
        var seen = Set<UUID>()
        func add(_ item: ClipboardItem) {
            if seen.insert(item.id).inserted { items.append(item) }
        }
        for model in models {
            if let item = model as? ClipboardItem { add(item) }
            if let tag = model as? Tag {
                for item in tag.items { add(item) }
            }
        }
        for item in items {
            guard let existing = try first(ClipboardItem.self, in: destination, where: { $0.id == item.id }) else { continue }
            var tags: [Tag] = []
            for tag in item.tags {
                if let match = try first(Tag.self, in: destination, where: { $0.id == tag.id }) {
                    tags.append(match)
                }
            }
            existing.tags = tags
        }
    }

    private static func first<T: PersistentModel>(_: T.Type, in context: ModelContext, where matches: (T) -> Bool) throws -> T? {
        try context.fetch(FetchDescriptor<T>()).first(where: matches)
    }
}
