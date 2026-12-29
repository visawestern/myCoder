/// Exact preparation failure, not a fabricated model response.
package enum OrdinaryHistoryFailureCopy {
    /// - Input: selected interface language.
    /// - Output: explanation of the failed ordinary history read and no send.
    /// - What: keeps the UI locale independent of model/user response language.
    /// - Dependencies: AppLanguage.
    package static func preparationUnavailable(_ language: AppLanguage) -> String {
        switch language {
        case .english: "The complete ordinary conversation could not be prepared. No model request was sent."
        case .russian: "Не удалось подготовить полную историю обычного диалога. Запрос модели не отправлен."
        case .spanish: "No se pudo preparar el historial completo de la conversación. No se envió ninguna solicitud al modelo."
        case .french: "Impossible de préparer l’historique complet de la conversation. Aucune requête n’a été envoyée au modèle."
        case .german: "Der vollständige Gesprächsverlauf konnte nicht vorbereitet werden. Es wurde keine Anfrage an das Modell gesendet."
        case .chineseSimplified: "无法准备完整的普通对话历史。未向模型发送请求。"
        case .japanese: "通常の会話履歴全体を準備できませんでした。モデルにはリクエストを送信していません。"
        case .korean: "전체 일반 대화 기록을 준비하지 못했습니다. 모델에 요청을 보내지 않았습니다."
        case .portuguese: "Não foi possível preparar o histórico completo da conversa. Nenhuma solicitação foi enviada ao modelo."
        case .arabic: "تعذّر إعداد سجل المحادثة العادية الكامل. لم يُرسل أي طلب إلى النموذج."
        }
    }
    /// - Input: Selected interface language, live settlement vs persisted unknown outcome.
    /// - Output: Localized explanation that no new request was sent.
    /// - What: Ask for a fresh explicit send after settlement, or recovery of an unknown result.
    /// - Dependencies: AppLanguage.
    package static func priorAttemptHeld(_ language: AppLanguage, settling: Bool) -> String {
        if settling {
            return switch language {
            case .english: "The previous request is still settling. Wait before sending again."
            case .russian: "Предыдущий запрос ещё завершается. Дождитесь его завершения перед новой отправкой."
            case .spanish: "La solicitud anterior aún está finalizando. Espera antes de enviar otra."
            case .french: "La requête précédente se termine encore. Attendez avant un nouvel envoi."
            case .german: "Die vorherige Anfrage wird noch abgeschlossen. Warten Sie vor dem erneuten Senden."
            case .chineseSimplified: "上一个请求仍在结束处理中。请等待后再发送。"
            case .japanese: "前のリクエストの終了処理中です。再送信する前にお待ちください。"
            case .korean: "이전 요청의 종료 처리가 진행 중입니다. 다시 보내기 전에 기다려 주세요."
            case .portuguese: "A solicitação anterior ainda está sendo finalizada. Aguarde antes de enviar outra."
            case .arabic: "لا يزال الطلب السابق قيد الإنهاء. انتظر قبل الإرسال مرة أخرى."
            }
        }
        return switch language {
        case .english: "An earlier action has an unknown outcome. Verify or recover it before sending again. No model request was sent."
        case .russian: "Итог предыдущего действия неизвестен. Проверьте или восстановите его перед новой отправкой. Запрос модели не отправлен."
        case .spanish: "Se desconoce el resultado de una acción anterior. Verifícalo o recupéralo antes de enviar otra solicitud. No se envió nada al modelo."
        case .french: "Le résultat d’une action précédente est inconnu. Vérifiez-le ou récupérez-le avant un nouvel envoi. Aucune requête n’a été envoyée au modèle."
        case .german: "Das Ergebnis einer früheren Aktion ist unbekannt. Prüfen oder stellen Sie es vor dem erneuten Senden wieder her. Es wurde keine Modellanfrage gesendet."
        case .chineseSimplified: "之前操作的结果未知。请验证或恢复后再发送。未向模型发送请求。"
        case .japanese: "以前の操作の結果が不明です。確認または復旧してから再送信してください。モデルには送信していません。"
        case .korean: "이전 작업의 결과를 알 수 없습니다. 확인하거나 복구한 뒤 다시 보내 주세요. 모델에 요청을 보내지 않았습니다."
        case .portuguese: "O resultado de uma ação anterior é desconhecido. Verifique-o ou recupere-o antes de enviar outra solicitação. Nada foi enviado ao modelo."
        case .arabic: "نتيجة إجراء سابق غير معروفة. تحقق منها أو استعدها قبل الإرسال مرة أخرى. لم يُرسل أي طلب إلى النموذج."
        }
    }

    /// - Input: Selected interface language.
    /// - Output: Localized no-final-answer notice.
    /// - What: Avoid fabricating model success.
    /// - Dependencies: AppLanguage.
    package static func noFinalAnswer(_ language: AppLanguage) -> String {
        switch language {
        case .english: "The model did not provide a final answer."
        case .russian: "Модель не дала итогового ответа."
        case .spanish: "El modelo no proporcionó una respuesta final."
        case .french: "Le modèle n’a pas fourni de réponse finale."
        case .german: "Das Modell hat keine abschließende Antwort gegeben."
        case .chineseSimplified: "模型没有给出最终回答。"
        case .japanese: "モデルは最終回答を返しませんでした。"
        case .korean: "모델이 최종 답변을 제공하지 않았습니다."
        case .portuguese: "O modelo não forneceu uma resposta final."
        case .arabic: "لم يقدم النموذج إجابة نهائية."
        }
    }

    /// - Input: Selected interface language.
    /// - Output: Localized pending-save notice.
    /// - What: Wait until the owned terminal presentation is saved before rolling back.
    /// - Dependencies: AppLanguage.
    package static func rollbackWait(_ language: AppLanguage) -> String {
        switch language {
        case .english: "Wait until the response is saved before rolling back."
        case .russian: "Дождитесь сохранения ответа перед откатом."
        case .spanish: "Espera a que se guarde la respuesta antes de revertir."
        case .french: "Attendez l’enregistrement de la réponse avant de revenir en arrière."
        case .german: "Warten Sie vor dem Rückgängigmachen, bis die Antwort gespeichert ist."
        case .chineseSimplified: "请等待回答保存完成后再回滚。"
        case .japanese: "回答の保存を待ってから元に戻してください。"
        case .korean: "응답이 저장된 후 되돌리세요."
        case .portuguese: "Aguarde o salvamento da resposta antes de reverter."
        case .arabic: "انتظر حتى يتم حفظ الإجابة قبل التراجع."
        }
    }

    /// - Input: Selected interface language.
    /// - Output: Localized stale route notice.
    /// - What: Do not claim a model request was sent after captured route changed.
    /// - Dependencies: AppLanguage.
    package static func routeChanged(_ language: AppLanguage) -> String {
        switch language {
        case .english: "The request route changed during preparation. No model request was sent."
        case .russian: "Маршрут запроса изменился при подготовке. Запрос модели не отправлен."
        case .spanish: "La ruta de la solicitud cambió durante la preparación. No se envió ninguna solicitud al modelo."
        case .french: "Le routage a changé pendant la préparation. Aucune requête n’a été envoyée au modèle."
        case .german: "Die Route hat sich während der Vorbereitung geändert. Es wurde keine Anfrage an das Modell gesendet."
        case .chineseSimplified: "请求路由在准备期间发生变化。未向模型发送请求。"
        case .japanese: "準備中にリクエストの経路が変更されました。モデルにはリクエストを送信していません。"
        case .korean: "준비 중 요청 경로가 변경되었습니다. 모델에 요청을 보내지 않았습니다."
        case .portuguese: "A rota da solicitação mudou durante a preparação. Nenhuma solicitação foi enviada ao modelo."
        case .arabic: "تغير مسار الطلب أثناء الإعداد. لم يُرسل أي طلب إلى النموذج."
        }
    }

}
