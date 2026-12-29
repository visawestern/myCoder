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


    /// - Input: selected UI language and whether the human row committed without ACK.
    /// - Output: localized hold notice, no success or provider claim.
    /// - What: explain why queued input was not dispatched and must not be repeated blindly.
    /// - Dependencies: AppLanguage.
    package static func queuedAppendHeld(_ language: AppLanguage, committed: Bool) -> String {
        if committed {
            return switch language {
            case .english: "The queued message was saved, but its acknowledgement was lost. No model request was sent. Do not resend it automatically."
            case .russian: "Сообщение из очереди сохранено, но подтверждение обработки потеряно. Запрос модели не отправлен. Не отправляйте его автоматически повторно."
            case .spanish: "El mensaje en cola se guardó, pero se perdió su confirmación. No se envió ninguna solicitud al modelo. No lo reenvíes automáticamente."
            case .french: "Le message en attente a été enregistré, mais sa confirmation a été perdue. Aucune requête n’a été envoyée au modèle. Ne le renvoyez pas automatiquement."
            case .german: "Die Nachricht in der Warteschlange wurde gespeichert, aber ihre Bestätigung ging verloren. Es wurde keine Modellanfrage gesendet. Senden Sie sie nicht automatisch erneut."
            case .chineseSimplified: "排队的消息已保存，但确认丢失。未向模型发送请求。请勿自动重发。"
            case .japanese: "キューのメッセージは保存されましたが、確認が失われました。モデルには送信していません。自動再送しないでください。"
            case .korean: "대기 중인 메시지는 저장됐지만 확인이 손실되었습니다. 모델에 요청을 보내지 않았습니다. 자동으로 다시 보내지 마세요."
            case .portuguese: "A mensagem na fila foi salva, mas sua confirmação foi perdida. Nenhuma solicitação foi enviada ao modelo. Não a reenvie automaticamente."
            case .arabic: "تم حفظ الرسالة في قائمة الانتظار، لكن تأكيدها فُقد. لم يُرسل أي طلب إلى النموذج. لا تُعد إرسالها تلقائيًا."
            }
        }
        return switch language {
        case .english: "The queued message could not be saved. It remains in the queue, and no model request was sent."
        case .russian: "Не удалось сохранить сообщение из очереди. Оно осталось в очереди, запрос модели не отправлен."
        case .spanish: "No se pudo guardar el mensaje en cola. Sigue en la cola y no se envió ninguna solicitud al modelo."
        case .french: "Le message en attente n’a pas pu être enregistré. Il reste en attente et aucune requête n’a été envoyée au modèle."
        case .german: "Die Nachricht konnte nicht gespeichert werden. Sie bleibt in der Warteschlange; es wurde keine Modellanfrage gesendet."
        case .chineseSimplified: "无法保存排队的消息。消息仍在队列中，未向模型发送请求。"
        case .japanese: "キューのメッセージを保存できませんでした。キューに残っており、モデルには送信していません。"
        case .korean: "대기 중인 메시지를 저장하지 못했습니다. 대기열에 남아 있으며 모델에는 요청을 보내지 않았습니다."
        case .portuguese: "Não foi possível salvar a mensagem. Ela permanece na fila, e nenhuma solicitação foi enviada ao modelo."
        case .arabic: "تعذّر حفظ الرسالة. لا تزال في قائمة الانتظار، ولم يُرسل أي طلب إلى النموذج."
        }
    }

    /// - Input: selected UI language.
    /// - Output: explicit held saved-queue owner warning.
    /// - What: retain unsaved or unavailable queued input, never retarget it silently.
    /// - Dependencies: AppLanguage.
    package static func queuedOwnerUnavailable(_ language: AppLanguage) -> String {
        switch language {
        case .english: "The original saved chat for this queued message is unavailable. The message was not sent. Edit it to send a new request."
        case .russian: "Исходный сохранённый чат сообщения из очереди недоступен. Сообщение не отправлено. Отредактируйте его для нового запроса."
        case .spanish: "El chat guardado original de este mensaje en cola no está disponible. El mensaje no se envió. Edítalo para enviar una nueva solicitud."
        case .french: "Le chat enregistré d’origine de ce message en attente est indisponible. Le message n’a pas été envoyé. Modifiez-le pour envoyer une nouvelle requête."
        case .german: "Der ursprüngliche gespeicherte Chat dieser Warteschlangennachricht ist nicht verfügbar. Die Nachricht wurde nicht gesendet. Bearbeiten Sie sie für eine neue Anfrage."
        case .chineseSimplified: "这条排队消息的原始已保存对话不可用。消息未发送。请编辑后提交新请求。"
        case .japanese: "キューのメッセージが属する元の保存済みチャットは利用できません。メッセージは送信されていません。編集して新しいリクエストを送信してください。"
        case .korean: "대기 중인 메시지의 원래 저장된 채팅을 사용할 수 없습니다. 메시지는 전송되지 않았습니다. 편집해서 새 요청을 보내세요."
        case .portuguese: "O chat salvo original desta mensagem na fila não está disponível. A mensagem não foi enviada. Edite-a para enviar uma nova solicitação."
        case .arabic: "المحادثة الأصلية المحفوظة لهذه الرسالة في قائمة الانتظار غير متاحة. لم تُرسل الرسالة. حرّرها لإرسال طلب جديد."
        }
    }
}
