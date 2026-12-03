import SwiftData

/// Every schema version and the stages between them. Every store opens through this plan.
///
/// **Rules for later versions** (docs/development/data-model.md, "Data model and sync"):
/// - Only `.lightweight(fromVersion:toVersion:)` stages: CloudKit accepts additive changes only, and a
///   custom stage would run on each device separately.
/// - A conversion of synced data is a one-time pass behind a flag, run after the store opened, never a
///   custom stage.
/// - A version is added only with a real model change: two versions with identical models have the same
///   checksum, which SwiftData rejects.
public enum DokumentumMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] {
        [
            DokumentumSchemaV1.self, DokumentumSchemaV2.self, DokumentumSchemaV3.self, DokumentumSchemaV4.self,
            DokumentumSchemaV5.self,
        ]
    }

    public static var stages: [MigrationStage] {
        [
            .lightweight(fromVersion: DokumentumSchemaV1.self, toVersion: DokumentumSchemaV2.self),
            .lightweight(fromVersion: DokumentumSchemaV2.self, toVersion: DokumentumSchemaV3.self),
            .lightweight(fromVersion: DokumentumSchemaV3.self, toVersion: DokumentumSchemaV4.self),
            .lightweight(fromVersion: DokumentumSchemaV4.self, toVersion: DokumentumSchemaV5.self),
        ]
    }

    /// The current schema version: the last of `schemas`. The one place that names it for the store
    /// (`ArchiveStore.schema`), the CloudKit schema initializer (`DebugSchemaInitializer.makeContainer(at:)`) and
    /// `RowStateTests`, so a new version needs no edit there (review B1 of pklnx/dokumentum-legacy#10).
    public static var current: any VersionedSchema.Type {
        // `schemas` is a literal with at least one element.
        schemas[schemas.count - 1]
    }
}
