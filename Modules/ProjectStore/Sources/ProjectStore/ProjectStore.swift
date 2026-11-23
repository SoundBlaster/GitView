import CoreData
import Foundation

public struct RepositoryInstallationAccess: Codable, Hashable, Sendable {
    public let installationID: Int64
    public let isSuspended: Bool
    public let revision: UUID

    public init(installationID: Int64, isSuspended: Bool = false) {
        self.installationID = installationID
        self.isSuspended = isSuspended
        self.revision = UUID()
    }
}

public struct RepositoryReference: Codable, Hashable, Sendable {
    public let id: Int64
    public let fullName: String
    public let isPrivate: Bool
    public let nodeID: String?
    public let syncPaused: Bool
    public let installationAccess: RepositoryInstallationAccess?
    public var canSynchronize: Bool { !syncPaused && installationAccess?.isSuspended != true }

    public init(id: Int64, fullName: String, isPrivate: Bool, nodeID: String? = nil, syncPaused: Bool = false,
                installationAccess: RepositoryInstallationAccess? = nil) {
        self.id = id; self.fullName = fullName; self.isPrivate = isPrivate; self.nodeID = nodeID; self.syncPaused = syncPaused
        self.installationAccess = installationAccess
    }
    private enum CodingKeys: String, CodingKey { case id, fullName, isPrivate, nodeID, syncPaused, installationAccess }
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        fullName = try container.decode(String.self, forKey: .fullName)
        isPrivate = try container.decode(Bool.self, forKey: .isPrivate)
        nodeID = try container.decodeIfPresent(String.self, forKey: .nodeID)
        syncPaused = try container.decodeIfPresent(Bool.self, forKey: .syncPaused) ?? false
        installationAccess = try container.decodeIfPresent(RepositoryInstallationAccess.self, forKey: .installationAccess)
    }

    public func applyingSourceMetadata(_ source: RepositoryReference) -> RepositoryReference {
        let access: RepositoryInstallationAccess?
        if let confirmed = source.installationAccess {
            let unchanged = installationAccess?.installationID == confirmed.installationID
                && installationAccess?.isSuspended == confirmed.isSuspended
            access = unchanged ? installationAccess
                : RepositoryInstallationAccess(installationID: confirmed.installationID, isSuspended: confirmed.isSuspended)
        } else {
            guard installationAccess?.isSuspended != true else { return self }
            access = installationAccess
        }
        return RepositoryReference(id: id, fullName: source.fullName, isPrivate: source.isPrivate,
                                   nodeID: source.nodeID ?? nodeID, syncPaused: syncPaused, installationAccess: access)
    }

    fileprivate func suspendingInstallation(ifListed suspendedInstallationIDs: Set<Int64>) -> RepositoryReference {
        guard isPrivate, let installationAccess, !installationAccess.isSuspended,
              suspendedInstallationIDs.contains(installationAccess.installationID) else { return self }
        return RepositoryReference(id: id, fullName: fullName, isPrivate: isPrivate, nodeID: nodeID, syncPaused: syncPaused,
                                   installationAccess: .init(installationID: installationAccess.installationID, isSuspended: true))
    }
}

public struct StoredProject: Hashable, Sendable, Identifiable {
    public let id: UUID
    public let accountID: Int64
    public let name: String
    public let repositories: [RepositoryReference]
}

public enum ProjectStoreError: Error, Equatable {
    case invalidProject
    case invalidStoredData
}

@MainActor public final class ProjectStore {
    private let container: NSPersistentContainer

    public convenience init(inMemory: Bool) throws {
        precondition(inMemory)
        try self.init(storeType: NSInMemoryStoreType, url: nil)
    }

    public convenience init(url: URL) throws {
        try self.init(storeType: NSSQLiteStoreType, url: url)
    }

    private init(storeType: String, url: URL?) throws {
        let model = NSManagedObjectModel()
        let entity = NSEntityDescription()
        entity.name = "ProjectRecord"
        entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        entity.properties = [
            Self.attribute("id", .UUIDAttributeType),
            Self.attribute("accountID", .integer64AttributeType),
            Self.attribute("name", .stringAttributeType),
            Self.attribute("repositories", .binaryDataAttributeType)
        ]
        entity.uniquenessConstraints = [["id"]]
        model.entities = [entity]
        container = NSPersistentContainer(name: "GitGridProjects", managedObjectModel: model)
        try container.persistentStoreCoordinator.addPersistentStore(ofType: storeType, configurationName: nil, at: url)
    }

    public func create(accountID: Int64, name: String, repositories: [RepositoryReference]) throws -> StoredProject {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard accountID > 0, !name.isEmpty, !repositories.isEmpty,
              repositories.allSatisfy({ $0.id > 0 && !$0.fullName.isEmpty }),
              Set(repositories.map(\.id)).count == repositories.count else { throw ProjectStoreError.invalidProject }
        let record = StoredProject(id: UUID(), accountID: accountID, name: name, repositories: repositories)
        let encodedRepositories = try JSONEncoder().encode(repositories)
        let object = NSEntityDescription.insertNewObject(forEntityName: "ProjectRecord", into: container.viewContext)
        object.setValue(record.id, forKey: "id")
        object.setValue(accountID, forKey: "accountID")
        object.setValue(name, forKey: "name")
        object.setValue(encodedRepositories, forKey: "repositories")
        do { try container.viewContext.save() }
        catch { container.viewContext.rollback(); throw error }
        return record
    }

    public func projects(accountID: Int64) throws -> [StoredProject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "ProjectRecord")
        request.predicate = NSPredicate(format: "accountID == %lld", accountID)
        request.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true), NSSortDescriptor(key: "id", ascending: true)]
        return try container.viewContext.fetch(request).map { object in
            guard let id = object.value(forKey: "id") as? UUID,
                  let account = object.value(forKey: "accountID") as? Int64,
                  let name = object.value(forKey: "name") as? String,
                  let data = object.value(forKey: "repositories") as? Data,
                  let repositories = try? JSONDecoder().decode([RepositoryReference].self, from: data) else { throw ProjectStoreError.invalidStoredData }
            return StoredProject(id: id, accountID: account, name: name, repositories: repositories)
        }
    }

    public func updateRepositories(accountID: Int64, projectID: UUID, repositories: [RepositoryReference]) throws -> StoredProject {
        guard accountID > 0, !repositories.isEmpty,
              repositories.allSatisfy({ $0.id > 0 && !$0.fullName.isEmpty }),
              Set(repositories.map(\.id)).count == repositories.count else { throw ProjectStoreError.invalidProject }
        let request = NSFetchRequest<NSManagedObject>(entityName: "ProjectRecord")
        request.predicate = NSPredicate(format: "id == %@ AND accountID == %lld", projectID as CVarArg, accountID)
        request.fetchLimit = 1
        guard let object = try container.viewContext.fetch(request).first,
              let name = object.value(forKey: "name") as? String else { throw ProjectStoreError.invalidProject }
        object.setValue(try JSONEncoder().encode(repositories), forKey: "repositories")
        do { try container.viewContext.save() }
        catch { container.viewContext.rollback(); throw error }
        return StoredProject(id: projectID, accountID: accountID, name: name, repositories: repositories)
    }

    /// Applies confirmed access and identity evidence to matching repositories for this account.
    public func reconcile(accountID: Int64, observed: [RepositoryReference], suspendedInstallationIDs: Set<Int64> = []) throws {
        guard accountID > 0, observed.allSatisfy({ $0.id > 0 && !$0.fullName.isEmpty }),
              Set(observed.map(\.id)).count == observed.count else { throw ProjectStoreError.invalidProject }
        let byID = Dictionary(uniqueKeysWithValues: observed.map { ($0.id, $0) })
        let request = NSFetchRequest<NSManagedObject>(entityName: "ProjectRecord")
        request.predicate = NSPredicate(format: "accountID == %lld", accountID)
        let records = try container.viewContext.fetch(request)
        var updates: [(NSManagedObject, Data)] = []
        for record in records {
            guard let data = record.value(forKey: "repositories") as? Data,
                  let current = try? JSONDecoder().decode([RepositoryReference].self, from: data) else {
                throw ProjectStoreError.invalidStoredData
            }
            let updated = current.map { reference -> RepositoryReference in
                if let source = byID[reference.id], source.installationAccess != nil {
                    return reference.applyingSourceMetadata(source)
                }
                let scoped = reference.suspendingInstallation(ifListed: suspendedInstallationIDs)
                return byID[reference.id].map { scoped.applyingSourceMetadata($0) } ?? scoped
            }
            if updated != current { updates.append((record, try JSONEncoder().encode(updated))) }
        }
        for (record, data) in updates { record.setValue(data, forKey: "repositories") }
        guard !updates.isEmpty else { return }
        do { try container.viewContext.save() }
        catch { container.viewContext.rollback(); throw error }
    }

    private static func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name; attribute.attributeType = type; attribute.isOptional = false
        return attribute
    }
}
