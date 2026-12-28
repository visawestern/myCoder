import MyCoderStorage

struct SkillCatalogSearchDraft: Equatable {
    var text = ""
    var category = ""
    var tag = ""
    var stack = ""
    var version = ""
    var evidence = VersionedSkillSearchQuery.Evidence.any

    var query: VersionedSkillSearchQuery? {
        .init(text: text, category: category.isEmpty ? nil : category,
              tag: tag.isEmpty ? nil : tag, stack: stack.isEmpty ? nil : stack,
              versionLabel: version.isEmpty ? nil : version, evidence: evidence,
              matchLastPrefix: true, includeReferenceOnly: true, limit: 24)
    }
}

enum SkillCatalogIndexReadStatus: Equatable {
    case idle, loading, ready, unavailable
}
