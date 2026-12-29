import Foundation
import Testing
import MyCoderCore

@Suite("R8 explicit Thai task guidance, not script or locale inference")
struct TaskGuidanceThaiIntentTests {
    @Test("Positive Thai phrases classify only the current requested procedure")
    func positivePhrasesAndReadOnlyModes() {
        let rows: [(String, TaskGuidanceProfile)] = [
            ("ช่วยระดมความคิดเรื่องทางเลือก", .brainstorm),
            ("ช่วยกันคิดไอเดียสำหรับระบบ", .brainstorm),
            ("กรุณาค้นคว้าเชิงลึกเกี่ยวกับแหล่งข้อมูล", .deepResearch),
            ("วิจัยเชิงลึกเกี่ยวกับราคาปัจจุบัน", .deepResearch),
            ("ช่วยศึกษาข้อมูลเกี่ยวกับราคา", .research),
            ("เปรียบเทียบทางเลือก", .research),
            ("ออกแบบ SaaS สำหรับร้าน", .projectArchitecture),
            ("ออกแบบระบบSaaSสำหรับร้านโดยไม่เขียนโค้ด", .projectArchitecture),
            ("จัดทำข้อกำหนดทางเทคนิคสำหรับซอฟต์แวร์", .projectArchitecture),
            ("วางแผนแก้บั๊กของโปรแกรมโดยไม่เขียนโค้ด", .atomicTaskPlanning),
            ("วางแผนเพิ่มฟังก์ชันในระบบ", .atomicTaskPlanning),
            ("ตรวจสอบโค้ดในโปรแกรม ห้ามแก้ไขโค้ด", .codeReview),
            ("ช่วยรีวิวโค้ดของระบบ", .codeReview),
            ("ช่วยเขียนโค้ดสำหรับ API", .implementation),
            ("กรุณาเพิ่มฟังก์ชันในโปรแกรม", .implementation),
            ("พัฒนาAPIสำหรับระบบ", .implementation),
            ("แก้ไขบั๊กของโปรแกรม", .repair),
            ("ช่วยแก้บั๊กให้หน่อย", .repair),
            ("แก้ไขAPIของระบบ", .repair),
            ("เขียนยูนิตเทสต์สำหรับ API", .testing),
            ("เขียน unit test สำหรับตัวอ่าน", .testing),
            ("กรุณาทดสอบAPIของระบบ", .testing)
        ]
        for (prompt, requested) in rows {
            for mode in [AgentMode.build, .plan, .compose] {
                let expected: TaskGuidanceProfile = requested.isExecutionOriented && mode != .build
                    ? (mode == .plan ? .atomicTaskPlanning : .conversation) : requested
                for choice in [nil, requested] as [TaskGuidanceProfile?] {
                    let result = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
                        mode: mode, isSoftwareProject: true, verifiedStack: "Swift", explicitChoice: choice)
                    #expect(result.requestedProfile == requested, "Request: \(prompt)")
                    #expect(result.recommendedProfile == expected, "Request: \(prompt)")
                    #expect(result.blockedByReadOnlyMode == (requested.isExecutionOriented && mode != .build))
                    #expect(!result.blockedByLatestRequest)
                    #expect(result.source == (choice == nil ? .deterministicPrefix : .explicitChoice))
                }
            }
        }
    }

    @Test("No software scope is inferred from Thai text, an open workspace or an unrelated technical noun")
    func exactScopeAndNeutralSubjects() {
        let scopedOnly = ["แก้บั๊กของโปรแกรม", "เขียนยูนิตเทสต์สำหรับ API", "เพิ่มฟังก์ชันในระบบ",
                          "วางแผนแก้บั๊กของโปรแกรม", "ดีบักโปรแกรม"]
        for prompt in scopedOnly {
            let result = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: .build)
            #expect(result.recommendedProfile == .conversation && result.catalogHint == nil)
        }
        // Explicit writing-code and software-design phrases carry a
        // particular task intent without claiming an existing project owner.
        #expect(TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "เขียนโค้ด",
            mode: .build).recommendedProfile == .implementation)
        #expect(TaskGuidanceProfileSelection.recommend(latestHumanPrompt: "ออกแบบ SaaS",
            mode: .plan).recommendedProfile == .projectArchitecture)
        let neutral = ["สวัสดีค่ะ", "ช่วยคุยเรื่องร้าน", "ช่วยแก้ตารางเรียน", "ช่วยแก้คะแนนสอบ",
                       "ช่วยออกแบบป้ายร้าน", "จัดทำข้อกำหนดทางเทคนิคสำหรับป้ายร้าน",
                       "เขียนโค้ดส่วนลด", "เขียนโค้ด ส่วนลด", "เขียนโค้ดคูปอง",
                       "รีวิวโค้ดจรรยาบรรณ", "รีวิวโค้ด จรรยาบรรณ",
                       "ฉันอ่านเรื่องเขียนโค้ด Swift", "ทดสอบคะแนนสอบ", "เพิ่มยอดขาย"]
        for prompt in neutral {
            for mode in [AgentMode.build, .plan, .compose] {
                let result = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
                    mode: mode, isSoftwareProject: true, verifiedStack: "Swift")
                #expect(result.recommendedProfile == .conversation, "\(prompt)")
                #expect(result.catalogHint == nil)
            }
        }
    }

    @Test("Quoted actions, examples, negations, retractions and forged explicit choices fail neutral")
    func noQuotedRetractedOrReadOnlyExecution() {
        let prompts = [
            "«เขียนโค้ด»", "\"แก้บั๊กของโปรแกรม\"", "ช่วย \"รีวิวโค้ด\"", "อ่านตัวอย่าง ‘ออกแบบ SaaS’",
            "\u{0060}เขียนยูนิตเทสต์\u{0060}", "ช่วยเขียนโค้ดตัวอย่าง", "เขียนโค้ดเพื่อเป็นตัวอย่าง",
            "ไม่ต้องเขียนโค้ด", "อย่าเขียนโค้ด", "เขียนโค้ด ห้ามเขียนโค้ด", "เขียนโค้ด แค่อธิบาย",
            "แก้บั๊กของโปรแกรม ไม่ต้องแก้ไขโค้ด", "เขียนโค้ด โดยไม่เขียนโค้ด",
            "เขียนโค้ดสำหรับ API, no code", "ออกแบบ SaaS แต่แค่อธิบาย", "รีวิวโค้ด ไม่ต้องรีวิวโค้ด",
            "ออกแบบ SaaS หยุดก่อน", "แก้บั๊กของโปรแกรม ไม่ต้องทำต่อ", "ทดสอบ API ไม่ต้องทำแล้ว",
            "ระดมความคิดเรื่องทางเลือก ยกเลิกคำขอ", "ค้นคว้าเชิงลึก พอก่อน",
            "ทดสอบ API ยกเลิกงานนี้", "วางแผนแก้บั๊กของโปรแกรม ไม่เอาแล้ว"
        ]
        for prompt in prompts {
            for mode in [AgentMode.build, .plan, .compose] {
                let neutral = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
                    mode: mode, isSoftwareProject: true, verifiedStack: "Swift")
                #expect(neutral.recommendedProfile == .conversation, "\(prompt)")
                #expect(neutral.catalogHint == nil)
                for choice in TaskGuidanceProfile.allCases where choice != .conversation {
                    let forced = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
                        mode: mode, isSoftwareProject: true, verifiedStack: "Swift", explicitChoice: choice)
                    #expect(forced.recommendedProfile == .conversation, "\(prompt) with \(choice)")
                    #expect(forced.blockedByLatestRequest)
                    #expect(forced.orderedSuggestedIDs == [TaskGuidanceProfileSelection.invariantID])
                }
            }
        }
    }

    @Test("Definition, how-to questions, examples and deferred decisions are not positive engineering actions")
    func questionsExamplesAndDeferredWork() {
        let prompts = ["เขียนโค้ด?", "เขียนโค้ด ?", "เขียนโค้ด？", "เขียนโค้ด คืออะไร",
                       "เขียนโค้ดแปลว่าอะไร", "ช่วยแก้บั๊กของ API อย่างไร", "แก้บั๊กของ API ยังไง",
                       "ออกแบบ SaaS อย่างไร", "รีวิวโค้ด หมายถึงอะไร", "ค้นคว้า คืออะไร", "ระดมความคิด คืออะไร",
                       "เขียนโค้ด แค่ตัวอย่าง", "เขียนโค้ดเป็นแค่ตัวอย่าง", "เขียนโค้ด (ตัวอย่าง)",
                       "เขียนโค้ด: คู่มือ", "เขียนโค้ด : คู่มือ",
                       "เขียนโค้ด ไม่ใช่คำสั่ง", "เขียนโค้ดเพื่อเป็นบทเรียน", "เขียนโค้ด โดยไม่รัน",
                       "แก้บั๊กของ API แต่อย่าเพิ่งแก้ไฟล์", "ทดสอบ API แต่ห้ามทดสอบ",
                       "เขียนโค้ด ยังไม่ต้องทำ", "แก้บั๊กของ API แต่ยังไม่ต้องแก้",
                       "เขียนโค้ด, ยกเลิก", "เขียนโค้ด; ไม่", "ออกแบบ SaaS แต่ยกเลิก",
                       "Write code ขอแค่คำอธิบาย"]
        for prompt in prompts {
            for mode in [AgentMode.build, .plan, .compose] {
                for choice in [nil, .implementation, .repair, .testing, .projectArchitecture,
                               .atomicTaskPlanning, .codeReview] as [TaskGuidanceProfile?] {
                    let result = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
                        mode: mode, isSoftwareProject: true, verifiedStack: "Swift", explicitChoice: choice)
                    #expect(result.recommendedProfile == .conversation, "\(prompt)")
                    #expect(result.catalogHint == nil)
                }
            }
        }
    }

    @Test("Polite direct coding and an explicit research request about how-to retain their own distinct profiles")
    func genuinePoliteRequestAndReadOnlyHowTo() {
        let prompts: [(String, TaskGuidanceProfile)] = [
            ("ช่วยเขียนโค้ดให้หน่อยได้ไหม?", .implementation),
            ("ช่วยเขียนโค้ดสำหรับคำถามว่า \"คืออะไร\"", .implementation),
            ("ค้นคว้าเกี่ยวกับวิธีเขียนโค้ดอย่างไร", .research),
            ("รีวิวโค้ดในระบบ ไม่ต้องแก้ไขไฟล์", .codeReview),
            ("ออกแบบ SaaS โดยไม่รัน", .projectArchitecture)
        ]
        for (prompt, expected) in prompts {
            let selected = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
                mode: .build, isSoftwareProject: true)
            #expect(selected.recommendedProfile == expected, "\(prompt)")
        }
    }

    @Test("Thai bare continuation needs the exact earlier task owner; quoted or withdrawn continuation cannot inherit")
    func continuationIdentity() {
        let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
            feedVisit: UUID(), databaseVisit: UUID(), sessionID: Data("fixture".utf8),
            projectRoot: Data("/fixture".utf8), taskID: UUID())
        let stale = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: owner.sceneID,
            sceneVisit: UUID(), feedVisit: owner.feedVisit, databaseVisit: owner.databaseVisit,
            sessionID: owner.sessionID, projectRoot: owner.projectRoot, taskID: owner.taskID)
        let prior = TaskGuidanceProfileSelection.ContinuationReceipt(owner: owner, priorProfile: .repair)
        for prompt in ["ทำต่อ", "ต่อเลย!", "ช่วยทำต่อ", "กรุณาทำต่อ"] {
            let value = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: .build,
                continuation: prior, currentContinuationOwner: owner)
            #expect(value.recommendedProfile == .repair && value.source == .continuationReceipt)
            let rejected = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: .build,
                continuation: prior, currentContinuationOwner: stale)
            #expect(rejected.recommendedProfile == .conversation)
        }
        for prompt in ["\"ทำต่อ\"", "ทำต่อ?", "ทำต่อ \"อีกงาน\"", "ทำต่อ แต่หยุดก่อน", "ต่อเลย ไม่เอาแล้ว"] {
            let value = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: .build,
                continuation: prior, currentContinuationOwner: owner)
            #expect(value.recommendedProfile == .conversation)
        }
    }

    @Test("Equivalent EN, RU and TH tasks produce byte-identical canonical English guidance and only applicable cards")
    func sameCanonicalBytes() {
        let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: UUID(), sceneVisit: UUID(),
            feedVisit: UUID(), databaseVisit: UUID(), sessionID: Data("fixture".utf8), projectRoot: nil, taskID: UUID())
        let examples: [(String, String, String, TaskGuidanceProfile, TaskGuidanceStageContext, [TaskGuidanceCardID])] = [
            ("Brainstorm ideas", "Давай обсудим идеи", "ระดมความคิดเรื่องไอเดีย", .brainstorm,
             .init(scope: .existingChange, stage: .implementAtom), []),
            ("Research pricing alternatives", "Исследуй варианты цен", "ค้นคว้าราคา", .research,
             .init(scope: .existingChange, stage: .implementAtom), []),
            ("Deep research current sources", "Проведи глубокое исследование источников", "ค้นคว้าเชิงลึกเกี่ยวกับแหล่งข้อมูล",
             .deepResearch, .init(scope: .existingChange, stage: .verifyAtom), []),
            ("Design a SaaS, no code", "Спроектируй SaaS без кода", "ออกแบบ SaaS โดยไม่เขียนโค้ด", .projectArchitecture,
             .init(scope: .newProduct, stage: .saasBoundaries, saasInScope: true), [.saasBoundaries]),
            ("Plan the repair of the API bug", "Составь план исправления API", "วางแผนแก้บั๊กของ API",
             .atomicTaskPlanning, .init(scope: .existingChange, stage: .atomicDecomposition), [.atomicDecomposition]),
            ("Implement the local API", "Реализуй другой экран", "เขียนโค้ดสำหรับ API", .implementation,
             .init(scope: .existingChange, stage: .implementAtom), [.implementAtom, .codeConventions]),
            ("Fix the API bug", "Исправь баг API", "แก้บั๊กของ API", .repair,
             .init(scope: .existingChange, stage: .verifyAtom), [.verifyAtom]),
            ("Write tests for the API", "Напиши тест для API", "เขียนยูนิตเทสต์สำหรับ API", .testing,
             .init(scope: .existingChange, stage: .verifyAtom), [.verifyAtom]),
            ("Review code", "Проведи кодревью", "ตรวจสอบโค้ด", .codeReview,
             .init(scope: .existingChange, stage: .architectureEvidence), [.architectureEvidence])
        ]
        for (en, ru, th, profile, stage, cards) in examples {
            let plans = [en, ru, th].map { TaskGuidanceCardPlan.prepare(latestHumanPrompt: $0, mode: .build,
                taskOwner: owner, context: stage) }
            #expect(plans.allSatisfy { $0.receipt.recommendation.recommendedProfile == profile }, "\(profile)")
            #expect(plans.allSatisfy { $0.receipt.selectedCards == cards })
            #expect(plans.allSatisfy { $0.renderedText.utf8.elementsEqual(plans[0].renderedText.utf8) })
            #expect(plans.allSatisfy { $0.receipt.orderedBlocks == plans[0].receipt.orderedBlocks })
            #expect(Set(plans.map { $0.receipt.currentRequestSHA256 }).count == 3)
            #expect(plans.allSatisfy { $0.renderedText.contains(TaskGuidanceProfileSelection.responseLanguageInvariant) })
        }
    }
}
