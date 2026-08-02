//
//  PersistenceModelTests.swift
//  AppTests
//

import CoreData
import Foundation
import Testing
@testable import CalSync

struct PersistenceModelTests {
    @Test func programmaticModelMatchesCheckedXcodeSchema() throws {
        let model = CalSyncManagedObjectModel.make()
        let repositoryRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let checkedModelURL = repositoryRoot
            .appending(path: "CalSync")
            .appending(path: "CalSync.xcdatamodeld")
            .appending(path: "CalSync.xcdatamodel")
            .appending(path: "contents")
        let checkedModel = try XMLDocument(contentsOf: checkedModelURL)
        let checkedEntities = try checkedModel.nodes(forXPath: "/model/entity")
            .compactMap { $0 as? XMLElement }

        #expect(Set(model.entitiesByName.keys) == ["SyncedEventLink", "SyncError"])

        for entity in model.entities {
            let entityName = try #require(entity.name)
            let checkedEntity = try #require(
                checkedEntities.first {
                    $0.attribute(forName: "name")?.stringValue == entityName
                }
            )
            let checkedClassName = checkedEntity.attribute(forName: "representedClassName")?.stringValue
            #expect(entity.managedObjectClassName.hasSuffix(checkedClassName ?? ""))

            let checkedAttributePairs: [(String, XMLElement)] = checkedEntity
                .elements(forName: "attribute")
                .compactMap { element in
                    guard let name = element.attribute(forName: "name")?.stringValue else {
                        return nil
                    }
                    return (name, element)
                }
            let checkedAttributes = Dictionary(uniqueKeysWithValues: checkedAttributePairs)
            #expect(Set(entity.attributesByName.keys) == Set(checkedAttributes.keys))

            for (name, attribute) in entity.attributesByName {
                let checkedAttribute = try #require(checkedAttributes[name])
                #expect(
                    checkedAttribute.attribute(forName: "attributeType")?.stringValue
                        == xmlName(for: attribute.attributeType)
                )
                #expect(
                    (checkedAttribute.attribute(forName: "optional")?.stringValue == "YES")
                        == attribute.isOptional
                )
            }
        }
    }

    @Test func inMemoryStoreLoadsProgrammaticModel() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let request = SyncedEventLink.fetchRequest()

        #expect(try context.count(for: request) == 0)
    }
}

private func xmlName(for type: NSAttributeType) -> String {
    switch type {
    case .stringAttributeType:
        "String"
    case .dateAttributeType:
        "Date"
    case .UUIDAttributeType:
        "UUID"
    default:
        String(describing: type)
    }
}
