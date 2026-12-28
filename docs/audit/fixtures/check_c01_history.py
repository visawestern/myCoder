#!/usr/bin/env python3
"""C01 offline historical audit. Requires the original local Git history."""

import argparse
from collections import Counter
import json
import os
import re
import subprocess
import sys
import unicodedata

sys.dont_write_bytecode = True
import check_c01_inventory as inventory
from check_c01_inventory import CATALOG, ROOT, blob, check, decode, digest, sha, unique


def local_git(*args, stdin=None):
    """Do not fetch even if the local repository is a partial clone."""
    env = dict(os.environ, GIT_NO_LAZY_FETCH="1", GIT_TERMINAL_PROMPT="0",
               GIT_ALLOW_PROTOCOL="", GIT_OPTIONAL_LOCKS="0")
    command = ["git", "--no-replace-objects", "-C", str(ROOT), *args]
    return subprocess.check_output(command, input=stdin, env=env)


def historical_objects(revision, paths):
    """Resolve tracked files in a local commit. Never fetch missing objects."""
    relative = [str(p.relative_to(ROOT)) for p in paths]
    output = local_git("ls-tree", "-r", revision, "--", *relative).decode()
    recorded = {}
    for row in output.splitlines():
        attrs, path = row.split("\t")
        mode, kind, oid = attrs.split()
        check(kind == "blob" and mode == "100644", f"{revision}: unexpected {path}")
        recorded[path] = oid
    check(set(relative) == set(recorded), f"{revision}: incomplete snapshot")
    for path, name in zip(paths, relative):
        check(blob(path.read_bytes()) == recorded[name], f"{revision}: changed {name}")


def targeted_rereviews(pack_id, rows):
    """Check the previous and replacement receipts independently of the book."""
    relevant = [e for e in rows if e["provenance"].get("reviewRevision", {}).get("reviewStatus")
                == "pending-independent-rereview"]
    if not relevant:
        return []
    check(pack_id in (15, 34, 36, 38), f"{pack_id}: new pending statement")
    targets = []
    manifests, receipts = set(), set()
    for index, e in enumerate(relevant, 1):
        p = e["provenance"]
        r, prior = p["independentReview"], p["reviewRevision"]
        body = e["content"]["expectedSHA256"]
        check(r["status"] == "accepted" and "rereview" in r["method"] and r["sourceCandidateIndex"] == index
              and prior["originalManifestBlob"] != r["sourceCandidateManifestBlob"]
              and prior["originalManifestSHA256"] != r["sourceCandidateManifestSHA256"]
              and digest(prior["originalBodySHA256"]) and prior["originalBodySHA256"] != body,
              f"{e['guideID']}: no distinct accepted revision")
        manifest = r["sourceCandidateManifestBlob"], r["sourceCandidateManifestSHA256"]
        key = "independentReviewReceipt" if pack_id in (15, 34) else "reviewReceipt"
        receipt = r[key + "Blob"], r[key + "SHA256"]
        check(digest(receipt[0], 40) and digest(receipt[1]), f"{e['guideID']}: receipt identity")
        manifests.add(manifest)
        receipts.add(receipt)
        if pack_id != 34:
            check(r["originalCandidateIndex"] == prior["originalCandidateIndex"] + 1, e["guideID"])
        if pack_id == 15:
            check(r["originalReviewedBodySHA256"] == body and r["reviewedBodyUnchanged"] is True
                  and r["rationale"].strip(), f"{e['guideID']}: TypeScript body")
        if pack_id in (36, 38):
            check(prior["priorReviewReceiptBlob"] == r["originalReviewReceiptBlob"] != r["reviewReceiptBlob"]
                  and prior["priorReviewReceiptSHA256"] == r["originalReviewReceiptSHA256"] != r["reviewReceiptSHA256"]
                  and r["reviewedBodySHA256"] != body and r["onlyPostReviewBodyChange"],
                  f"{e['guideID']}: review chain")
        if pack_id == 34:
            check(prior["originalCandidateIndex"] == p["legalMetadataSupersession"]["originalCandidateIndex"]
                  and prior["priorReviewReceiptBlob"] != r["independentReviewReceiptBlob"]
                  and prior["priorReviewReceiptSHA256"] != r["independentReviewReceiptSHA256"],
                  f"{e['guideID']}: Kotlin receipt")
        targets.append(e["guideID"])
    check(len(manifests) == len(receipts) == 1, f"{pack_id}: inconsistent rereview set")
    return targets


def separate_excerpts(rows):
    statuses = Counter()
    for e in rows:
        p = e["provenance"]
        link = p.get("separateGuidanceExcerptCandidate")
        if link is None:
            continue
        r = p["independentReview"]
        check(link["reviewStatus"].endswith("not-a-selected-reference-note") and digest(link["excerptSHA256"])
              and link["editionBodySHA256"] == e["content"]["expectedSHA256"]
              and link.get("reviewedEditionBodySHA256") == r.get("reviewedBodySHA256")
              and all(link[k] == r[k] for k in ("sourceCandidateManifestBlob", "sourceCandidateManifestSHA256",
                                                "sourceCandidateIndex")), f"{e['guideID']}: excerpt linkage")
        statuses[link["reviewStatus"]] += 1
    return statuses


def historic_bodies(rows):
    """Locate original manifests if available, without inferring their content."""
    manifests, phrases = {}, Counter()
    markers = ("Независимая редакционная проверка зафиксирована в метаданных пакета.",
               "независимая редакционная проверка зафиксирована отдельно",
               "Независимая техническая проверка справки зафиксирована")
    for e in rows:
        r = e["provenance"]["independentReview"]
        if not (r.get("onlyPostReviewBodyChange") or r.get("editorialStatusNormalization")):
            continue
        body = e["content"]["markdownUTF8"]
        matches = [x for x in markers if x in body.split("\n## ")[-1]]
        check(len(matches) == 1, f"{e['guideID']}: status clause in final section")
        phrases[matches[0]] += 1
        manifests[r["sourceCandidateManifestBlob"]] = r["sourceCandidateManifestSHA256"]
    check(sum(phrases.values()) == 710, "normalization population")
    query = "".join(f"{oid}\n" for oid in sorted(manifests)).encode()
    results = local_git("cat-file", "--batch-check", stdin=query).decode().splitlines()
    present = 0
    for result in results:
        oid, kind, *_ = result.split()
        if kind == "missing":
            continue
        check(kind == "blob" and sha(local_git("cat-file", "blob", oid)) == manifests[oid],
              f"unexpected source manifest {oid}")
        present += 1
    return dict(statusPhrases=phrases, distinctCandidateManifests=len(manifests), locallyAvailable=present)


def example_coverage(rows):
    """Count distinct exercise texts without titles, attributions or headings."""
    examples = []
    for e in rows:
        sections = re.split(r"^## +([^\n]+)\n+", e["content"]["markdownUTF8"], flags=re.M)
        titles, contents = sections[1::2], sections[2::2]
        check(len(titles) >= 4 and all(t.strip() for t in contents) and e["stack"]
              and e["licenseID"] and e["licenseNotice"].strip(), f"{e['guideID']}: section coverage")
        if "independentReview" in e["provenance"]:
            check(titles[-1].startswith(("Происхождение", "Источник", "Основание"))
                  and re.search("пример|фикстур|провер|критери|синтетич|тест|эталон", titles[-2], re.I),
                  f"{e['guideID']}: example layout")
            sample = contents[-2]
        else:
            sample = contents[titles.index("Пример")]
        normalized = unicodedata.normalize("NFKC", sample).casefold()
        examples.append(re.sub(r"\W+", " ", normalized).strip())
    return len(unique(examples, "normalized example"))


def verify_apache(rows):
    """Compare the installed attribution and complete files to the admission commit."""
    legal = inventory.legal_artifacts()
    files = [CATALOG / (d["resourceName"] + ".txt") for d in legal.values()]
    files.extend((ROOT / "myCoder/StorageTests/VersionedReviewedApachePackTests.swift",
                  ROOT / "myCoder/PassiveUITests/NativeApprovedApacheLegalDisclosureTests.swift"))
    historical_objects("6573dd97", files)
    book = local_git("cat-file", "blob", "0468e646:docs/audit/myCoder-next-improvement-book.html").decode()
    check(all(term in book for term in ("6573dd97", "45 Kotlin/Android", "56 связанных полных правовых текстов",
                                         "фактическое раскрытие полного LICENSE+NOTICE")), "Apache admission report")
    sources, links = Counter(), Counter()
    for e in rows:
        p = e["provenance"]
        check(e["licenseID"] == "Apache-2.0"
              and p["fullLicenseDistributionState"] == "legal-delivery-acceptance-required"
              and p["editorialStatusNormalization"]["reviewState"] == "pending-independent-status-only-review"
              and p["independentReview"]["status"] == "accepted", f"{e['guideID']}: legal status")
        for a in p["bundledLegalArtifacts"]:
            d = legal[a["id"]]
            check(d["sourceRepo"] == p["sourceRepo"] and d["sourceCommit"] == p["commit"]
                  and a["sha256"] == d["sha256"] and a["id"] in e["licenseNotice"]
                  and a["sha256"] in e["licenseNotice"], f"{e['guideID']}: attribution linkage")
            links[d["kind"]] += 1
        sources[p["sourceRepo"]] += 1
    check(sources == {"JetBrains/kotlin-web-site": 30, "Kotlin/kotlinx.coroutines": 11,
                      "android/nowinandroid": 3, "androidx/androidx": 1}
          and links == {"license": 45, "notice": 11}, "Apache associations")
    return {"byRepository": sources, "boundFullTexts": links, "uniqueFiles": len(legal)}


def acceptance():
    report = inventory.audit()
    files = {n: CATALOG / f"versioned_reviewed_reference_pack_{n:03}.json" for n in range(1, 52)}
    historical_objects("e0ac2c29", list(files.values()))
    for revision, group in (("7d5c21fb", [15]), ("6573dd97", [34]), ("72890428", [36]), ("773408ba", [38])):
        historical_objects(revision, [files[n] for n in group])
    packs = {n: decode(path.read_bytes())["editions"] for n, path in files.items()}
    proof = {}
    for n, rows in packs.items():
        ids = targeted_rereviews(n, rows)
        if ids:
            proof[f"{n:03}"] = ids
    check({k: len(v) for k, v in proof.items()} == {"015": 5, "034": 5, "036": 6, "038": 10},
          "changed pending group")
    rows = [e for group in packs.values() for e in group]
    excerpts = separate_excerpts(rows)
    check(sum(excerpts.values()) == 271 and excerpts["pending-separate-independent-content-review-not-a-selected-reference-note"] == 34,
          "changed excerpt population")
    apache = verify_apache(packs[34])
    new_rows = [e for n in inventory.PINS for e in
                decode((CATALOG / f"versioned_reviewed_reference_pack_{n:03}.json").read_bytes())["editions"]]
    examples = example_coverage(inventory.seed() + rows + new_rows)
    check(examples == report["editions"], "example count")
    excluded = set(proof["015"] + proof["036"] + proof["038"])
    excluded.update(e["guideID"] for e in packs[34])
    return dict(guideIDs=report["guides"], historicalEditions=len(rows), flaggedRereviews=proof,
                normalizedExamples=examples, historicManifests=historic_bodies(rows),
                separateExcerpts=excerpts, apache=apache, historicHashes=report["legacyReview"],
                withoutPending=report["guides"] - sum(map(len, proof.values())),
                withoutApache=report["guides"] - len(packs[34]), withoutApacheOrPending=report["guides"] - len(excluded))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    try:
        result = acceptance()
        if args.json:
            print(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True))
        else:
            print(f"001–051 · {result['historicalEditions']} изданий совпадают с опубликованным срезом e0ac2c29.")
            print("26 старых pending-independent-rereview имеют отдельные accepted с другими манифестами.")
            print("034 · 45 редакций, 45 полных LICENSE, 11 NOTICE. 34 pending по выдержкам относятся к отдельным записям.")
            print(f"Примеров с уникальным текстом {result['normalizedExamples']}. "
                  f"Уникальных ID {result['guideIDs']}, без 26 — {result['withoutPending']}, без 034 — {result['withoutApache']}, "
                  f"без 034 и всех 26 с прежним pending — {result['withoutApacheOrPending']}.")
            hist = result["historicManifests"]
            print(f"710 прежних текстов · в Git найдено манифестов {hist['locallyAvailable']}/{hist['distinctCandidateManifests']}. "
                  "Объём правок до публикации не установлен.")
    except (OSError, ValueError, KeyError, IndexError, TypeError, subprocess.CalledProcessError) as error:
        sys.exit(f"C01 history FAIL · {error}")
