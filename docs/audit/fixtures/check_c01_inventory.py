#!/usr/bin/env python3
"""Offline C01 audit. Run with Python 3, optionally --json for full distributions.

Counts immutable editions in the manual seed and packs 001–055. The nine seed
notes, active skills and provisional excerpts are not additional editions.
The check covers bytes and recorded claims, not reviewer independence, semantic
uniqueness, execution, legal acceptance or remote source availability.
"""

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import re
import sys
import unicodedata


ROOT = Path(__file__).resolve().parents[3]
STORAGE = ROOT / "myCoder/Sources/Storage"
CATALOG = STORAGE / "Resources/Catalog"
CASES = Path("docs/audit/fixtures/C01PracticeCases.jsonl")
SWIFT_GUIDE = "manual-swift-architecture-planning"

# Captured from the ordered, canonical candidate and review arrays before
# packaging. Review projection keeps exactly slug, sha256, status and reason.
# The pre-conversion input-line receipt for 055 is outside that projection.
PINS = {
    52: ("js", 128, "b5140f8c19a267b11714d2afc27feba2bc1907fc0c68dd8aaefe8af18c21c782",
         "716b36b8eb92f36819b45e67370b720638ae0aff7f9ea3f4fd9fd6f6d014c436"),
    53: ("go", 128, "c0f06089e65c119205742c250e2ed6f5992465d6c530c6a7f03443d3bcc5271e",
         "0826acb0c6fb9f51d2525736821659e31fadb8641f7b85e82b4b2d6603d2c37e"),
    54: ("py", 128, "767708ac90b80ef37fe11ab1b887f00281f069c03fde6805ad8c0d213556e54a",
         "90cfe6739c6ecbc152da129f03084424a0654d02a5c68fc11dbf5c0029249f42"),
    55: ("own", 28, "474aa64e6f4bd82d44445f16b961bf0e1706d814bcc092c78328a9415d4bea78",
         "5b06eb17126efd4690a6a7779c29527385eb3de1335c6b99cf45957cddece413"),
}


def check(ok, message):
    if not ok:
        raise ValueError(message)


def unique(values, label):
    seen = set()
    for value in values:
        check(value not in seen, f"duplicate {label}: {str(value)[:140]}")
        seen.add(value)
    return seen


def object_fields(items):
    unique((k for k, _ in items), "JSON key")
    return dict(items)


def decode(raw):
    return json.loads(raw, object_pairs_hook=object_fields)


def canonical(obj):
    return json.dumps(obj, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()


def sha(raw):
    return hashlib.sha256(raw).hexdigest()


def blob(raw):
    return hashlib.sha1(f"blob {len(raw)}\0".encode() + raw).hexdigest()


def digest(value, length=64):
    return isinstance(value, str) and len(value) == length and re.fullmatch("[a-f0-9]+", value)


def descriptors(name, field):
    """Only accept the literal Swift descriptor lists used in this checkout."""
    swift = (STORAGE / (name + ".swift")).read_text(encoding="utf-8")
    body = swift.split(f"static let {field}: [Descriptor] = [", 1)[1].split("\n    ]", 1)[0]
    pattern = r"Descriptor\(([^()]+)\)"
    check(not re.sub(pattern, "", body).strip(" ,\t\n"), f"unsupported Swift in {name}")
    result = {}
    for literal in re.findall(pattern, body):
        fields = re.sub(r"(^|,\s*)(\w+):", r'\1"\2":', literal)
        fields = re.sub(r'"kind":\s*\.(license|notice)', r'"kind":"\1"', fields)
        row = decode("{" + fields + "}")
        check(row["id"] not in result, f"duplicate descriptor {row['id']}")
        result[row["id"]] = row
    return result


def pinned_manifest(name, expected, size):
    raw = (CATALOG / (name + ".json")).read_bytes()
    check(0 < len(raw) <= size and sha(raw) == expected, f"{name}: size or SHA-256")
    return decode(raw)


def seed():
    def pin(swift, key="reviewedManifestSHA256"):
        text = (STORAGE / (swift + ".swift")).read_text(encoding="utf-8")
        values = re.findall(rf'private static let {key} = "([a-f0-9]{{64}})"', text)
        check(len(values) == 1, f"{swift}: {key}")
        return values[0]

    main = pin("VersionedManualSkillSeed")
    notes = "VersionedManualSkillReferenceSeed"
    data = pinned_manifest("versioned_manual_skill_seed", main, 524288)
    ref = pinned_manifest("versioned_manual_skill_reference_seed", pin(notes), 65536)
    check(data["format"] == "mycoder-manual-skill-seed-v1" and
          ref["format"] == "mycoder-reviewed-own-reference-note-seed-v1" and
          main == ref["sourceManifestSHA256"] == pin(notes, "reviewedSourceManifestSHA256"), "seed binding")
    rows = data["editions"]
    check(data["editionCount"] == ref["editionCount"] == len(rows) == len(ref["notes"]) == 9 and
          data["logicalGuideCount"] == ref["logicalGuideCount"] == len({e["guideID"] for e in rows}) == 8,
          "seed counts")
    path = CATALOG / "agent_resource_catalog.json"
    originals = decode(path.read_bytes())["manualReferences"]
    records = {(r["id"], r["version"]): r for r in originals}
    check(len(records) == len(originals) == 9, "manualReferences")
    targets = {}
    for e in rows:
        gid, version, p = e["guideID"], e["versionLabel"], e["provenance"]
        record = records[gid, version]
        check(re.fullmatch("manual-[a-z0-9-]+", gid) and re.fullmatch(r"\d+(\.\d+)*", version)
              and e["head"] == ("keep" if (gid, version) == (SWIFT_GUIDE, "1.0") else "ifAbsent")
              and e["sourceOrigin"] == "github:visawestern/myCoder"
              and e["sourceLocator"] == f"{path.relative_to(ROOT)}#manualReferences[id={gid}]"
              and e["sourceRevision"] == "sha256:" + p["canonicalRecordSHA256"]
              and sha(canonical(record)) == p["canonicalRecordSHA256"]
              and digest(p["catalogCommit"], 40) and digest(p["catalogBlob"], 40)
              and p["compatibilityEvidence"] is None and p["licensePath"] == "LICENSE"
              and e["licenseID"] == "MIT" and e["licenseNotice"].encode() == (ROOT / "LICENSE").read_bytes(),
              f"seed identity: {gid}@{version}")
        target = {k: e[k] for k in ("guideID", "versionLabel", "sourceOrigin", "sourceLocator", "sourceRevision")}
        target["bodySHA256"] = e["content"]["expectedSHA256"]
        targets[gid, version] = target
    unique((r["editorialID"] for r in ref["notes"]), "note ID")
    for note in ref["notes"]:
        target = note["target"]
        check(target == targets.pop((target["guideID"], target["versionLabel"]))
              and note["head"] == "ifAbsent" and note["runtimeVerification"] is None
              and sha(note["text"].encode()) == note["noteSHA256"], f"note: {note['editorialID']}")
    check(not targets, "missing seed reference")
    return rows


def legal_artifacts():
    legal = descriptors("VersionedReviewedLegalArtifacts", "approvedDescriptors")
    check(len(legal) == 5, "legal artifact count")
    for key, d in legal.items():
        raw = (CATALOG / (d["resourceName"] + ".txt")).read_bytes()
        check(len(raw) == d["byteCount"] and sha(raw) == d["sha256"] and blob(raw) == d["sourceBlob"],
              f"legal artifact: {key}")
    return legal


def validate_pack_row(e, legal):
    gid, p = e["guideID"], e["provenance"]
    review = p["independentReview"]
    anchor = p.get("sourceAnchor")
    locator = p["path"] + ("#" + anchor if anchor else "")
    check(e["head"] == "ifAbsentOnInsert" and e["authorDeclared"] == p["localEditor"]
          and e["sourceOrigin"] == "github:" + p["sourceRepo"] and e["sourceLocator"] == locator
          and e["sourceRevision"] == f"git-blob:{p['sourceBlob']};editorial-body-sha256:{e['content']['expectedSHA256']}"
          and digest(p["commit"], 40) and digest(p["sourceBlob"], 40) and digest(p["sourceSHA256"])
          and (not anchor or (p["sourceAnchorStartLine"] > 0 and digest(p["sourceAnchorSectionSHA256"]))),
          f"source identity: {gid}")
    check(p["runtimeVerification"] is None and review["status"] == "accepted" and review["method"].strip()
          and review["dateUTC"] == p["editorialReviewedDate"] and review["sourceCandidateIndex"] > 0
          and digest(review["sourceCandidateManifestBlob"], 40) and digest(review["sourceCandidateManifestSHA256"]),
          f"independentReview: {gid}")
    links = p.get("bundledLegalArtifacts", [])
    expected = {k for k, d in legal.items() if (d["sourceRepo"], d["sourceCommit"]) == (p["sourceRepo"], p["commit"])}
    check(bool(links) == (e["licenseID"] == "Apache-2.0") and
          unique((a["id"] for a in links), "legal link") == expected, f"legal links: {gid}")
    for link in links:
        d = legal[link["id"]]
        check(link["sha256"] == d["sha256"] and (d["kind"] == "notice" or
              (p["licensePath"], p["licenseBlob"], p["licenseSHA256"]) ==
              (d["sourcePath"], d["sourceBlob"], d["sha256"])), f"legal binding: {gid}")
    return expected


def restore_candidate(number, index, e):
    gid, p = e["guideID"], e["provenance"]
    review = p["independentReview"]
    prefix = f"reviewed-{PINS[number][0]}-"
    start, end = p["sourceAnchorStartLine"], p["sourceAnchorEndLineExclusive"] - 1
    anchor = f"L{start}" if start == end else f"L{start}-L{end}"
    check(gid.startswith(prefix) and e["versionLabel"] == "reviewed-reference-2026-12-28.1"
          and start <= end and p["sourceAnchor"] == anchor and review["sourceCandidateIndex"] == index,
          f"candidate index/anchor: {gid}")
    c = {key: e[key] for key in ("name", "summary", "category", "tags", "stack")}
    c.update(slug=gid[len(prefix):], repo=p["sourceRepo"], commit=p["commit"], path=p["path"],
             start=start, end=end, license=e["licenseID"], licensePath=p["licensePath"],
             symbol=p["sourceAnchorOriginalLabel"], version=p["upstreamVersionDeclared"])
    parts = e["content"]["markdownUTF8"].split("\n\n")
    source = (f"{c['repo']} · {c['version']} · {c['symbol']}\n"
              f"https://github.com/{c['repo']}/blob/{c['commit']}/{e['sourceLocator']}")
    check(len(parts) in (11, 12) and parts[:2] == ["# " + c["name"], c["summary"]]
          and parts[2:9:2] == ["## Решение", "## Граница применимости", "## Контрольный пример", "## Основание"]
          and parts[9] == source and parts[-1].startswith("Редакция OpenAI Codex от 2026-12-28."),
          f"candidate Markdown: {gid}")
    c["method"], c["limit"], c["example"] = parts[3:8:2]
    if len(parts) == 12:
        label = "Дополнительный источник · "
        check(parts[10].startswith(label), f"additional source: {gid}")
        c["reference"] = parts[10][len(label):]
    # The published example spells out a zero-width joiner. Reverse only
    # this exact change in 052/59, after checking the published body hash.
    if (number, index) == (52, 59):
        phrase = "последовательности U+1F469 U+200D U+1F4BB"
        check(gid == "reviewed-js-emoji-counter" and c["example"].count(phrase) == 1, "U+200D")
        c["example"] = c["example"].replace(phrase, '"\U0001f469\u200d\U0001f4bb"')
    reason_prefix = "Независимое сопоставление примера и ожидаемого результата. "
    reason = review["method"][len(reason_prefix):]
    check(sha(canonical(c)) == review["sourceCandidateSHA256"]
          and review["method"].startswith(reason_prefix) and reason.strip(), f"candidate SHA-256/reason: {gid}")
    receipt = dict(slug=c["slug"], status=review["status"], sha256=review["sourceCandidateSHA256"], reason=reason)
    return c, receipt


def verify_candidates(number, rows):
    _, count, manifest_pin, review_pin = PINS[number]
    candidates, receipts = zip(*(restore_candidate(number, i, e) for i, e in enumerate(rows, 1)))
    raw = canonical(candidates)
    check(len(rows) == count and sha(raw) == manifest_pin and sha(canonical(receipts)) == review_pin,
          f"{number}: candidate manifest or review array")
    manifest_blob = blob(raw)
    for e in rows:
        review = e["provenance"]["independentReview"]
        check(review["sourceCandidateManifestSHA256"] == manifest_pin and
              review["sourceCandidateManifestBlob"] == manifest_blob, f"candidate manifest: {e['guideID']}")
    if number == 55:
        data = (ROOT / CASES).read_bytes()
        lines = data.splitlines(keepends=True)
        check(len(lines) == count, "local case count")
        for i, (e, c, line) in enumerate(zip(rows, candidates, lines), 1):
            p = e["provenance"]
            fields = {k: v for k, v in c.items() if k not in ("repo", "commit", "path", "start", "end", "license", "licensePath")}
            check(c["path"] == str(CASES) and c["start"] == c["end"] == i and decode(line) == fields
                  and sha(line) == p["sourceAnchorSectionSHA256"] and sha(data) == p["sourceSHA256"]
                  and blob(data) == p["sourceBlob"], f"local case {i}")
    return dict(count=count, manifestSHA256=manifest_pin, manifestBlob=manifest_blob, reviewProjectionSHA256=review_pin)


def check_rows(rows):
    for e in rows:
        gid, c, p = e["guideID"], e["content"], e["provenance"]
        check(re.fullmatch("[a-z0-9-]+", gid) and e["versionLabel"].strip() == e["versionLabel"] != ""
              and c["kind"] == "reviewedBody" and c["markdownUTF8"].strip()
              and sha(c["markdownUTF8"].encode()) == c["expectedSHA256"], f"body/ID: {gid}")
        notice = e["licenseNotice"].encode()
        separate = "licenseNoticeSHA256" in p
        check(separate == bool(p.get("licenseNoticeKind")) and digest(p["licenseBlob"], 40)
              and digest(p["licenseSHA256"]) and sha(notice) == p.get("licenseNoticeSHA256", p["licenseSHA256"])
              and (separate or blob(notice) == p["licenseBlob"]), f"license notice: {gid}")


def check_identities(rows):
    ids = Counter(e["guideID"] for e in rows)
    check(len(ids) == 2051 and len(rows) == 2052 and {k: v for k, v in ids.items() if v > 1} == {SWIFT_GUIDE: 2}
          and {e["versionLabel"] for e in rows if e["guideID"] == SWIFT_GUIDE} == {"1.0", "1.1"}, "guide counts")
    unique(((e["guideID"], e["versionLabel"]) for e in rows), "guide@version")
    unique(((e["sourceOrigin"], e["sourceLocator"], e["sourceRevision"]) for e in rows), "source")
    unique((e["content"]["expectedSHA256"] for e in rows), "body SHA-256")
    for field in ("name", "summary"):
        unique((" ".join(unicodedata.normalize("NFKC", e[field]).casefold().split()) for e in rows), field)
    prov = [e["provenance"] for e in rows if "independentReview" in e["provenance"]]
    reviews = [p["independentReview"] for p in prov]
    unique(((r["sourceCandidateManifestSHA256"], r["sourceCandidateIndex"]) for r in reviews), "candidate index")
    for items, key in ((prov, "source"), (prov, "license"), (reviews, "sourceCandidateManifest")):
        by_blob = {}
        for item in items:
            b, h = item[key + "Blob"], item[key + "SHA256"]
            check(by_blob.setdefault(b, h) == h, f"{key}: conflicting hashes for {b}")


def old_review(rows):
    # These are three different receipt fields. Count distinct rows separately
    # so an acceptedBodySHA256 also found as originalReviewedBodySHA256 is not added twice.
    keys = ("reviewedBodySHA256", "originalReviewedBodySHA256", "acceptedBodySHA256")
    fields = {k: Counter() for k in keys}
    outcomes, declarations = Counter(), Counter()
    for e in rows:
        p = e["provenance"]
        r, current = p["independentReview"], e["content"]["expectedSHA256"]
        states = set()
        for key in keys:
            if key not in r:
                continue
            state = "match" if r[key] == current else "different"
            annotation = "onlyPostReviewBodyChange" if key == "reviewedBodySHA256" else "editorialStatusNormalization"
            check(digest(r[key]) and (state == "match" or "pending" in r.get(annotation, "").lower()),
                  f"{e['guideID']}: unexplained {key}")
            fields[key][state] += 1
            states.add(state)
        if "different" in states:
            outcomes["different"] += 1
            labels = [k for k in ("onlyPostReviewBodyChange", "editorialStatusNormalization") if r.get(k)]
            check(len(labels) == 1, f"{e['guideID']}: ambiguous normalization")
            declarations[labels[0]] += 1
        else:
            outcomes["match" if states else "absent"] += 1
        # Pack 034 also has a separate status-only revision receipt outside
        # independentReview. Do not silently fold it into the three fields.
        previous = p.get("editorialStatusNormalization", {}).get("previousAcceptedBodySHA256")
        if previous:
            check(digest(previous) and previous != current and not states, f"{e['guideID']}: legal revision")
            declarations["separatePreviousAcceptedBodySHA256"] += 1
    check(outcomes == {"match": 291, "different": 710, "absent": 630} and
          fields["reviewedBodySHA256"] == {"match": 88, "different": 377}, "legacy review totals")
    return {"byField": fields, "distinctEditions": outcomes, "declarations": declarations}


def distribution(rows):
    counts = defaultdict(Counter)
    for e in rows:
        p = e["provenance"]
        for key in ("category", "versionLabel", "sourceOrigin", "licenseID", "head"):
            counts[key][e[key]] += 1
        counts["content.kind"][e["content"]["kind"]] += 1
        counts["primaryStack"][e["stack"][0].casefold()] += 1
        counts["stack"].update(set(tag.casefold() for tag in e["stack"]))
        if "independentReview" not in p:
            continue
        counts["upstreamVersionDeclared"][p["upstreamVersionDeclared"] or "(absent)"] += 1
        for key in ("independentReview.status", "editorialState", "editorialRevisionStatus",
                    "reviewRevision.reviewStatus", "reviewRevision.status", "fullLicenseDistributionState",
                    "editorialStatusNormalization.reviewState", "separateGuidanceExcerptCandidate.reviewStatus"):
            value = p
            for field in key.split("."):
                value = value.get(field, {})
            if value:
                counts[key][value] += 1
    return counts


def flags(group):
    """Metadata conflicts may overlap and do not change edition totals."""
    counts = Counter()
    for e in group:
        p = e["provenance"]
        for key in ("reviewRevision", "separateGuidanceExcerptCandidate", "editorialStatusNormalization"):
            item = p.get(key, {})
            status = item.get("reviewStatus") or item.get("reviewState", "")
            if status.startswith(("pending-", "content-candidate-")):
                counts[status] += 1
        if p.get("fullLicenseDistributionState"):
            counts[p["fullLicenseDistributionState"]] += 1
    return counts


def audit():
    rows = seed()
    check_rows(rows)
    legal = legal_artifacts()
    descriptors_by_id = descriptors("VersionedReviewedReferencePackApprovedDescriptors", "entries")
    check(list(descriptors_by_id) == [f"reviewed-reference-pack-{n:03}" for n in range(1, 56)], "pack IDs/order")
    files = {f.name for f in CATALOG.glob("versioned_reviewed_reference_pack_*.json")}
    check(files == {f"versioned_reviewed_reference_pack_{n:03}.json" for n in range(1, 56)}, "pack file set")
    manifests, replays, used_legal = {}, {}, set()
    for number, (pack_id, d) in enumerate(descriptors_by_id.items(), 1):
        name = f"versioned_reviewed_reference_pack_{number:03}"
        check(d["resourceName"] == name, pack_id)
        m = pinned_manifest(name, d["manifestSHA256"], 8388608)
        group = m["editions"]
        check(m["format"] == "mycoder-reviewed-reference-pack-v1" and m["packID"] == pack_id
              and m["approvalState"] == "independently-reviewed" and 1 <= len(group) <= 128
              and len(group) == m["editionCount"] == d["editionCount"]
              and len({e["guideID"] for e in group}) == m["logicalGuideCount"] == d["logicalGuideCount"]
              and {e["licenseID"] for e in group} == unique(d["allowedLicenses"], "allowedLicense"), pack_id)
        check_rows(group)
        used = set().union(*(validate_pack_row(e, legal) for e in group))
        check(used == unique(d.get("requiredLegalArtifactIDs", []), "legal artifact ID"), pack_id)
        used_legal.update(used)
        manifests[pack_id] = dict(count=len(group), sha256=d["manifestSHA256"], statusFlags=flags(group))
        if number in PINS:
            replays[pack_id] = verify_candidates(number, group)
        rows.extend(group)
    check(used_legal == set(legal), "unused legal artifacts")
    check_identities(rows)
    legacy = rows[9:-sum(x["count"] for x in replays.values())]
    return dict(guides=len({e["guideID"] for e in rows}), editions=len(rows), seedGuides=8, seedEditions=9,
                separateSeedNotes=9, legalArtifacts=len(legal), packs=manifests, candidates=replays,
                legacyEditions=len(legacy), legacyReview=old_review(legacy), statusFlags=flags(rows),
                distribution=distribution(rows))


def print_summary(result):
    d, old = result["distribution"], result["legacyReview"]
    states, changes, issues = old["distinctEditions"], old["declarations"], result["statusFlags"]
    checked = " ".join(f"{k[-3:]}={v['count']}" for k, v in result["candidates"].items())
    stack = ", ".join(f"{k} {n}" for k, n in d["primaryStack"].most_common(6))
    print(f"OK C01 · guideID {result['guides']}, изданий {result['editions']} (reviewedBody). "
          "Seed 8/9, 001–051 1631/1631, 052–055 412/412. Отдельно 9 заметок.")
    print("55 дескрипторов, хэши файлов, текстов, лицензий и 5 правовых вложений сверены. "
          "Дубликатов ID+версия, источника+ревизии, тела, названия или резюме нет.")
    print(f"Категорий {len(d['category'])}, репозиториев {len(d['sourceOrigin'])}, версий изданий {len(d['versionLabel'])}. "
          f"У {d['upstreamVersionDeclared']['(absent)']} изданий пакетов upstreamVersionDeclared пуст. Первый тег стека · {stack}.")
    print(f"independentReview.accepted {d['independentReview.status']['accepted']}. "
          f"Кандидаты, манифесты и решения сверены · {checked}. Для 052/59 восстановлен U+200D.")
    details = ", ".join(f"{k} {v['different']}/{sum(v.values())}" for k, v in old["byField"].items())
    print(f"001–051 · исторические SHA-256 отличаются · {details}.")
    print(f"По этим полям у {states['different']} изданий заявлена правка статуса "
          f"({changes['onlyPostReviewBodyChange']} onlyPostReviewBodyChange, "
          f"{changes['editorialStatusNormalization']} editorialStatusNormalization), "
          f"у {states['match']} хэш совпал, у {states['absent']} полей нет. Объём правок без исходных текстов не доказан.")
    print(f"Вложенные статусы пересекаются · повторная проверка pending {issues['pending-independent-rereview']}, "
          f"проверка статуса pending {issues['pending-independent-status-only-review']} "
          f"(отдельный прежний хэш в 034), приёмка лицензий required {issues['legal-delivery-acceptance-required']}, "
          f"проверка выдержок pending {issues['pending-separate-independent-content-review-not-a-selected-reference-note']}.")
    print("Проверены локальные данные. Сетевые источники, независимость рецензента и исполнение примеров не проверялись.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true", help="include all per-edition distributions and manifest digests")
    args = parser.parse_args()
    try:
        report = audit()
        if args.json:
            print(json.dumps(report, ensure_ascii=False, sort_keys=True, indent=2))
        else:
            print_summary(report)
    except (OSError, ValueError, KeyError, IndexError, TypeError, AttributeError) as error:
        sys.exit(f"C01 FAIL · {type(error).__name__} · {error}")
