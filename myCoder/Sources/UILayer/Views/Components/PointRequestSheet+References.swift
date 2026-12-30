import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

extension PointRequestSheet {
    var memoryReferences: some View {
        ForEach(Array((details?.references ?? []).enumerated()), id: \.offset) { _, reference in
            VStack(alignment: .leading, spacing: 3) {
                Text((reference.kind == .goal ? PointCopy.goal : .memory).localized(language)).fontWeight(.medium)
                Text(verbatim: PointRecordedDisplay.text(reference.label, language: language))
                if let source = reference.source, let date = reference.date {
                    Text(verbatim: PointCopy.source.localized(language) + " · "
                        + PointRecordedDisplay.identifier(source, language: language) + " · "
                        + PointTimeline.timestamp(date, language: language))
                        .foregroundStyle(.secondary).font(.caption)
                }
            }
        }
    }

    @ViewBuilder var guideReferences: some View {
        if let guides = snapshot.guides, !guides.isEmpty {
            Text(PointCopy.relatedGuides.localized(language)).fontWeight(.semibold)
            ForEach(Array(guides.prefix(5).enumerated()), id: \.offset) { _, guide in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: PointRecordedDisplay.text(guide.title, language: language)
                        + " · " + PointRecordedDisplay.identifier(guide.version, language: language)).fontWeight(.medium)
                    let label: PointCopy = switch guide.status {
                    case .metadata: .localOnly
                    case .excluded: .excludedGuide
                    case .included: .includedGuide
                    }
                    Text(verbatim: label.localized(language) + " · " + PointCopy.matchingGuide.localized(language))
                    if guide.status == .included, let note = guide.note,
                       PointSkillRecommendationProjection.digest(note) == guide.noteSHA256 {
                        Text(verbatim: PointRecordedDisplay.text(note, language: language))
                    }
                    // Observed project family is not a claim about installed version compatibility.
                    if let stack = guide.declaredStack, let topics = guide.matchedTopics, !topics.isEmpty {
                        Text(verbatim: PointRecordedDisplay.identifier(stack, language: language)
                            + " · " + topics.map { PointRecordedDisplay.text($0, language: language) }.joined(separator: ", "))
                            .foregroundStyle(.secondary)
                    }
                    Text(PointCopy.stackUnknown.localized(language)).foregroundStyle(.secondary)
                    DisclosureGroup(PointCopy.source.localized(language)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: PointRecordedDisplay.identifier(guide.source, language: language))
                            Text(verbatim: PointRecordedDisplay.identifier(guide.revision, language: language))
                            if let digest = guide.editionSHA256 {
                                Text(verbatim: "SHA-256 · " + PointRecordedDisplay.identifier(digest, language: language))
                            }
                            if let digest = guide.preparedTextSHA256 {
                                Text(verbatim: PointCopy.input.localized(language) + " SHA-256 · "
                                    + PointRecordedDisplay.identifier(digest, language: language))
                            }
                        }.textSelection(.enabled).font(.caption)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
