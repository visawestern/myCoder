import Foundation

/// Conservative Thai task vocabulary. A positive literal action is required;
/// language, script, repository presence and an unrelated technical word are
/// never a working task, proof of scope, or tool authorization.
enum TaskGuidanceThaiIntent {
    /// - Input: bounded, already quote-filtered human request, verified software
    ///   scope and the caller's language-independent planning/execution vetoes.
    /// - Output: one explicit Thai profile or nil; no language/stack inference.
    /// - What: recognize specific Thai imperative phrases, including natural
    ///   adjacent Thai words; only confirmed software scope enables repair/test
    ///   and existing-change actions. Read-only planning remains separate.
    /// - Dependencies: TaskGuidanceProfile, anchored action matching.
    static func classify(_ text: String, softwareScope: Bool,
                         planningAllowed: Bool, executionAllowed: Bool) -> TaskGuidanceProfile? {
        let request = withoutCourtesy(text)
        // A definition question about the named action is not that action.
        guard !definitionQuestion(request) else { return nil }
        if action(request, ["ระดมความคิด", "ช่วยกันคิดไอเดีย", "ลองคิดไอเดีย"]) {
            return .brainstorm
        }
        if action(request, ["ค้นคว้าเชิงลึก", "วิจัยเชิงลึก", "ศึกษาเชิงลึก"]) {
            return .deepResearch
        }
        if planningAllowed {
            if action(request, ["ออกแบบสถาปัตยกรรมซอฟต์แวร์", "ออกแบบสถาปัตยกรรมโปรแกรม",
                                "ออกแบบซอฟต์แวร์", "ออกแบบ saas", "ออกแบบsaas",
                                "ออกแบบระบบ saas", "ออกแบบระบบsaas",
                                "สร้าง saas", "สร้างsaas", "จัดทำข้อกำหนดทางเทคนิคสำหรับซอฟต์แวร์",
                                "จัดทำข้อกำหนดทางเทคนิคสำหรับแอป"]) {
                return .projectArchitecture
            }
            if softwareScope, action(request, ["วางแผนแก้บั๊ก", "วางแผนแก้ไขบั๊ก",
                                                "วางแผนแก้ไข api", "วางแผนแก้ไขapi",
                                                "วางแผนเพิ่มฟังก์ชัน", "วางแผนปรับโครงสร้างโค้ด"]) {
                return .atomicTaskPlanning
            }
        }
        if action(request, ["ค้นคว้า", "ศึกษาข้อมูล", "วิจัย", "เปรียบเทียบ"]) {
            return .research
        }
        if planningAllowed, action(request, ["รีวิวโค้ด", "ตรวจสอบโค้ด"]) {
            return .codeReview
        }
        guard executionAllowed else { return nil }
        if action(request, ["เขียนโค้ด"]) { return .implementation }
        guard softwareScope else { return nil }
        if action(request, ["เขียนยูนิตเทสต์", "เขียน unit test", "เพิ่ม unit test",
                            "ทดสอบ api", "ทดสอบapi", "เขียนเทสต์สำหรับโค้ด",
                            "ทดสอบฟังก์ชัน"]) { return .testing }
        if action(request, ["แก้บั๊ก", "แก้ไขบั๊ก", "ดีบัก", "แก้ไข api", "แก้ไขapi",
                            "แก้ไขข้อผิดพลาดของโค้ด"]) { return .repair }
        if action(request, ["เพิ่มฟังก์ชัน", "พัฒนา api", "พัฒนาapi", "ปรับโครงสร้างโค้ด",
                            "สร้างโมดูล", "สร้างคอมโพเนนต์"]) { return .implementation }
        return nil
    }

    /// - Input: already normalized literal Thai request, possibly with no word spaces.
    /// - Output: explicit create/design + new + SaaS start only.
    /// - What: no generic architecture, question or authority inference; the caller applies its affirmative vetoes.
    /// - Dependencies: fixed Thai courtesy and recognized subject-boundary connectors.
    static func explicitNewSaaSStart(_ text: String) -> Bool {
        let request = withoutCourtesy(text)
        let bare = request.trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
        if ["สร้าง saas", "สร้างsaas", "สร้าง saasหน่อย", "สร้างsaasหน่อย"].contains(bare) { return true }
        let phrases = ["สร้าง", "ออกแบบ", "สร้างระบบ", "ออกแบบระบบ"].flatMap { verb in
            ["\(verb) saas ใหม่", "\(verb)saasใหม่", "\(verb) saasใหม่", "\(verb)saas ใหม่"]
        }
        let connectors = ["สำหรับ", "เพื่อ", "เกี่ยวกับ", "ให้", "หน่อย", "ด้วย", "ครับ", "ค่ะ", "คะ"]
        return phrases.contains { phrase in
            guard request.hasPrefix(phrase) else { return false }
            let rest = request.dropFirst(phrase.count)
            guard let first = rest.first else { return true }
            let tail = rest.drop(while: { $0.isWhitespace })
            let noun = tail.prefix(while: { $0.isLetter })
            let components: Set<Substring> = ["module", "modules", "feature", "features", "endpoint", "endpoints",
                "component", "components", "plugin", "plugins"]
            guard !components.contains(noun), !["โมดูล", "ฟีเจอร์", "คอมโพเนนต์", "ปลั๊กอิน", "เอ็นด์พอยต์"]
                .contains(where: { tail.hasPrefix($0) }) else { return false }
            return first.isWhitespace || [".", "!", ",", ":", "?", "？"].contains(first)
                || connectors.contains(where: { rest.hasPrefix($0) })
        }
    }

    /// - Input: a normalized request with an optional literal Thai courtesy prefix.
    /// - Output: only the suffix after one courtesy prefix, or unchanged text.
    /// - What: "ช่วยเขียนโค้ด..." can match without a space; a non-Thai
    ///   imperative is not newly recognized through this private matcher.
    /// - Dependencies: Swift String prefix and whitespace trimming.
    private static func withoutCourtesy(_ text: String) -> String {
        if text.hasPrefix("ช่วยกัน") { return text }
        for prefix in ["ช่วย", "กรุณา"] where text.hasPrefix(prefix) {
            return String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    /// - Input: request and precise whole-purpose candidate phrases.
    /// - Output: true at a phrase boundary or an explicitly admitted Thai connector.
    /// - What: Thai need not have spaces between words; reject arbitrary
    ///   glued suffixes (e.g. a discount code) rather than guessing words.
    /// - Dependencies: anchored String prefix and a fixed connector vocabulary.
    private static func action(_ text: String, _ phrases: [String]) -> Bool {
        let connectors = ["สำหรับ", "เกี่ยวกับ", "เรื่อง", "ของ", "ใน", "ให้", "เพื่อ", "กับ",
                          "จาก", "ที่", "นี้", "หน่อย", "ด้วย", "ครับ", "ค่ะ", "คะ",
                          "ข้อมูล", "ราคา", "ทางเลือก", "ไอเดีย", "ระบบ", "เว็บ", "โปรแกรม", "แอป"]
        return phrases.contains { phrase in
            guard text.hasPrefix(phrase) else { return false }
            let rest = text.dropFirst(phrase.count)
            guard let first = rest.first else { return true }
            let following = rest.drop(while: { $0.isWhitespace })
            if following.first == "?" || following.first == "？" { return false }
            if following.first == ":" {
                let heading = following.dropFirst().drop(while: { $0.isWhitespace })
                if ["คู่มือ", "วิธี", "ตัวอย่าง", "คำอธิบาย"].contains(where: { heading.hasPrefix($0) }) {
                    return false
                }
            }
            return first.isWhitespace || first.isPunctuation
                || connectors.contains(where: { rest.hasPrefix($0) })
        }
    }

    /// - Input: unquoted normalized human text.
    /// - Output: whether the text directly asks for a definition of an action.
    /// - What: definitions of coding, research or review are not requests to perform them.
    /// - Dependencies: fixed Thai definition-question expressions.
    private static func definitionQuestion(_ text: String) -> Bool {
        ["คืออะไร", "หมายถึงอะไร", "แปลว่าอะไร", "มีความหมายว่าอะไร"]
            .contains { text.contains($0) }
    }

    /// - Input: unquoted normalized human text.
    /// - Output: whether it asks how to do an action or specifically requests instruction/examples.
    /// - What: veto engineering action/review when the user wants instructions;
    ///   an explicit research request may still investigate a how-to question.
    /// - Dependencies: definitionQuestion and Thai instructional expressions.
    private static func instructionalRedirect(_ text: String) -> Bool {
        definitionQuestion(text) || ["อย่างไร", "ยังไง", "ขอวิธี", "ขอคำแนะนำ", "อธิบายวิธี",
            "ขอคำอธิบาย", "ขอแค่คำอธิบาย", "ขอคู่มือ", "แค่ตัวอย่าง", "เพียงยกตัวอย่าง",
            "(ตัวอย่าง)", "[ตัวอย่าง]", "ไม่ใช่คำสั่ง", "เพื่อเป็นบทเรียน"]
            .contains { text.contains($0) }
    }

    /// - Input: unquoted normalized request.
    /// - Output: whether Thai phrasing explicitly requests no execution or only prose/examples.
    /// - What: execution requires current affirmative intent after these vetoes.
    /// - Dependencies: fixed Thai negative phrases, no semantic inference.
    static func readOnlyQualifier(_ text: String) -> Bool {
        instructionalRedirect(text) || ["ไม่ต้องแก้ไขโค้ด", "ห้ามแก้ไขโค้ด", "อย่าแก้โค้ด", "ไม่เปลี่ยนโค้ด",
         "ไม่แก้ไขไฟล์", "ห้ามแก้ไขไฟล์", "ไม่ต้องรัน", "ห้ามรัน", "อย่ารัน", "โดยไม่รัน",
         "อย่าเพิ่งเขียนโค้ด", "ยังไม่ต้องแก้", "อย่าเพิ่งแก้", "ห้ามแก้ไฟล์",
         "ไม่ต้องทดสอบ", "ห้ามทดสอบ", "โดยไม่เขียนโค้ด", "โดยไม่แก้โค้ด",
         "ไม่เขียนโค้ด", "ไม่ต้องลงมือทำ",
         "อธิบายเท่านั้น", "แค่อธิบาย", "แค่แปล", "เพียงตัวอย่าง", "เป็นตัวอย่าง", "แค่ยกตัวอย่าง"]
            .contains { text.contains($0) }
    }

    /// - Input: unquoted normalized request.
    /// - Output: true only when the user explicitly redirects the requested engineering
    ///   plan or review to conversation, translation, or an example.
    /// - What: no-code remains compatible with genuine design/review.
    /// - Dependencies: fixed Thai read-only redirect phrases.
    static func engineeringRedirect(_ text: String) -> Bool {
        instructionalRedirect(text) || ["อธิบายเท่านั้น", "แค่อธิบาย", "แค่แปล", "เพียงตัวอย่าง", "เป็นตัวอย่าง",
         "แค่ยกตัวอย่าง", "พูดคุยเท่านั้น", "ไม่ต้องออกแบบ", "ไม่ต้องวางแผน", "ไม่ต้องตรวจสอบโค้ด",
         "ไม่ต้องรีวิวโค้ด", "ห้ามรีวิวโค้ด"]
            .contains { text.contains($0) }
    }

    /// - Input: unquoted normalized request.
    /// - Output: explicit non-software uses of the word code in Thai.
    /// - What: a coupon or code of conduct does not become a coding task;
    ///   actual technical fixes with separate requirements remain distinct.
    /// - Dependencies: fixed literal ambiguous-prefix exclusions.
    static func nonSoftwareQualifier(_ text: String) -> Bool {
        ["เขียนโค้ดส่วนลด", "เขียนโค้ด ส่วนลด", "เขียนโค้ดคูปอง", "เขียนโค้ด คูปอง",
         "รีวิวโค้ดจรรยาบรรณ", "รีวิวโค้ด จรรยาบรรณ", "ตรวจสอบโค้ดจรรยาบรรณ", "ตรวจสอบโค้ด จรรยาบรรณ"]
            .contains { text.contains($0) }
    }

    /// - Input: unquoted normalized request.
    /// - Output: explicit later cancellation/retraction marker in Thai.
    /// - What: a clear later stop defeats all prior or explicit selections.
    /// - Dependencies: fixed retraction phrases.
    static func retracted(_ text: String) -> Bool {
        let phrases = ["หยุดก่อน", "พอก่อน", "ยกเลิกคำขอ", "ยกเลิกงานนี้", "ยกเลิกคำสั่งนี้",
                       "ไม่ต้องทำต่อ", "ยังไม่ต้องทำ", "ไม่ต้องทำอันนี้", "ไม่ทำแล้ว", "ไม่ทำต่อแล้ว"]
        if phrases.contains(where: { text.contains($0) }) { return true }
        let ending = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return [", ยกเลิก", "; ยกเลิก", ", ไม่", "; ไม่", " แต่ยกเลิก", " แต่ไม่", ", หยุด", "; หยุด"]
            .contains { ending.hasSuffix($0) }
    }
}
