import SwiftData

/// Copies edits that have not been saved onto a freshly opened store connection.
/// A broken connection cannot save them itself, and the new connection would otherwise open without them.
@MainActor
enum UnsavedEdits {
    static func carry(from source: ModelContext, to destination: ModelContext) {
        let deletedIDs = Set(source.deletedModelsArray.map(\.persistentModelID))
        for model in source.insertedModelsArray where !deletedIDs.contains(model.persistentModelID) {
            insert(model, into: destination)
        }
        let insertedIDs = Set(source.insertedModelsArray.map(\.persistentModelID))
        for model in source.changedModelsArray {
            let identifier = model.persistentModelID
            if insertedIDs.contains(identifier) || deletedIDs.contains(identifier) { continue }
            update(model, in: destination)
        }
        for model in source.deletedModelsArray {
            delete(model, in: destination)
        }
    }

    private static func insert(_ model: any PersistentModel, into destination: ModelContext) {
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
            destination.insert(Tag(name: tag.name, colorHex: tag.colorHex))
        case let item as ClipboardItem:
            destination.insert(ClipboardItem(id: item.id, content: item.content, sourceApp: item.sourceApp, timestamp: item.timestamp, isPinned: item.isPinned, imageData: item.imageData, thumbnailData: item.thumbnailData, imageHash: item.imageHash))
        default:
            break
        }
    }

    private static func update(_ model: any PersistentModel, in destination: ModelContext) {
        switch model {
        case let app as IgnoredApp:
            guard let existing = first(IgnoredApp.self, in: destination, where: { $0.id == app.id }) else { return }
            existing.bundleId = app.bundleId
            existing.name = app.name
            existing.isEnabled = app.isEnabled
        case let pattern as IgnoredPattern:
            guard let existing = first(IgnoredPattern.self, in: destination, where: { $0.id == pattern.id }) else { return }
            existing.name = pattern.name
            existing.pattern = pattern.pattern
            existing.isEnabled = pattern.isEnabled
        case let rule as TransformRule:
            guard let existing = first(TransformRule.self, in: destination, where: { $0.id == rule.id }) else { return }
            existing.name = rule.name
            existing.pattern = rule.pattern
            existing.replacement = rule.replacement
            existing.sourceAppFilter = rule.sourceAppFilter
            existing.isEnabled = rule.isEnabled
            existing.order = rule.order
        case let hook as Hook:
            guard let existing = first(Hook.self, in: destination, where: { $0.id == hook.id }) else { return }
            existing.name = hook.name
            existing.pattern = hook.pattern
            existing.command = hook.command
            existing.sourceAppFilter = hook.sourceAppFilter
            existing.isEnabled = hook.isEnabled
            existing.order = hook.order
        case let action as ContextAction:
            guard let existing = first(ContextAction.self, in: destination, where: { $0.id == action.id }) else { return }
            existing.name = action.name
            existing.command = action.command
            existing.contentFilter = action.contentFilter
            existing.replacesClipboard = action.replacesClipboard
            existing.showNotification = action.showNotification
            existing.isEnabled = action.isEnabled
            existing.order = action.order
        case let pattern as RedactionPattern:
            guard let existing = first(RedactionPattern.self, in: destination, where: { $0.id == pattern.id }) else { return }
            existing.name = pattern.name
            existing.pattern = pattern.pattern
            existing.category = pattern.category
            existing.isEnabled = pattern.isEnabled
            existing.isBuiltIn = pattern.isBuiltIn
        case let item as ClipboardItem:
            guard let existing = first(ClipboardItem.self, in: destination, where: { $0.id == item.id }) else { return }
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

    private static func delete(_ model: any PersistentModel, in destination: ModelContext) {
        switch model {
        case let app as IgnoredApp:
            if let existing = first(IgnoredApp.self, in: destination, where: { $0.id == app.id }) { destination.delete(existing) }
        case let pattern as IgnoredPattern:
            if let existing = first(IgnoredPattern.self, in: destination, where: { $0.id == pattern.id }) { destination.delete(existing) }
        case let rule as TransformRule:
            if let existing = first(TransformRule.self, in: destination, where: { $0.id == rule.id }) { destination.delete(existing) }
        case let hook as Hook:
            if let existing = first(Hook.self, in: destination, where: { $0.id == hook.id }) { destination.delete(existing) }
        case let action as ContextAction:
            if let existing = first(ContextAction.self, in: destination, where: { $0.id == action.id }) { destination.delete(existing) }
        case let pattern as RedactionPattern:
            if let existing = first(RedactionPattern.self, in: destination, where: { $0.id == pattern.id }) { destination.delete(existing) }
        case let item as ClipboardItem:
            if let existing = first(ClipboardItem.self, in: destination, where: { $0.id == item.id }) { destination.delete(existing) }
        default:
            break
        }
    }

    private static func first<T: PersistentModel>(_: T.Type, in context: ModelContext, where matches: (T) -> Bool) -> T? {
        guard let models = try? context.fetch(FetchDescriptor<T>()) else { return nil }
        return models.first(where: matches)
    }
}
